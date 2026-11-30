import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/app_data.dart';
import '../data/urgency.dart';
import '../models/models.dart';
import 'config.dart';
import 'context.dart';
import 'settings.dart';
import 'tools.dart';
import 'types.dart';

/// One piece of an answer, in the order the model wrote it.
sealed class AiPart {
  const AiPart();
}

class AiTextPart extends AiPart {
  final String text;
  const AiTextPart(this.text);
}

/// A native card from show_widget (docs/AI.md, Widgets). [input] is the
/// validated call input.
class AiWidgetPart extends AiPart {
  final String kind;
  final Map<String, dynamic> input;
  const AiWidgetPart(this.kind, this.input);
}

enum AiActionState { pending, confirmed, declined }

/// An action waiting for the student (docs/AI.md, Actions). The screen does
/// the action on Confirm and settles it with [AiChat.settle].
class AiActionPart extends AiPart {
  final String tool; // draft_mail, mark_deadline_done
  final Map<String, dynamic> input;
  final Deadline? deadline; // mark_deadline_done's item
  AiActionState state = AiActionState.pending;
  final _done = Completer<Map<String, dynamic>>();
  AiActionPart(this.tool, this.input, {this.deadline});
}

/// One question and its answer as the screen shows it.
class AiTurn {
  final String question;
  final bool harder; // "Think harder" asked it
  final AiTier tier;
  final AiTierModel model;
  final parts = <AiPart>[];
  String? step; // "Reading deadlines…" while working
  bool working = true;
  AiError? error;
  String? note; // cut off, declined, too many steps
  AiTurn(this.question, this.tier, this.model, {this.harder = false});
}

/// A chat with the model: the turns on screen, the history sent, and the tool
/// loop (docs/AI.md, The loop). Kept in memory only.
class AiChat extends ChangeNotifier {
  final AiConfig config;
  final AiSettings settings;
  final Map<String, AiProvider> providers;
  final AppData data;
  final DateTime Function() clock;
  final AiReadTools _read;

  AiChat({required this.config, required this.settings, required this.providers, required this.data, this.clock = DateTime.now})
      : _read = AiReadTools(data, clock: clock);

  final turns = <AiTurn>[];
  final _history = <AiMessage>[];
  bool _disposed = false;

  bool get busy => turns.isNotEmpty && turns.last.working;

  static const maxRequests = 8;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void newChat() {
    if (busy) return;
    turns.clear();
    _history.clear();
    _changed();
  }

  AiProviderInfo get _info => config.providers[settings.provider] ?? config.providers.values.first;

  /// Asks [question]; [tier] overrides the setting and the routing.
  Future<void> ask(String question, {AiTier? tier, bool harder = false}) async {
    final q = question.trim();
    if (q.isEmpty || busy) return;
    final chosen = tier ?? settings.model ?? config.route(q, turns.length);
    final turn = AiTurn(q, chosen, _info.tiers[chosen]!, harder: harder);
    turns.add(turn);
    _history.add(AiMessage(AiRole.user, [AiText(appContext(data, settings.scopes, clock())), AiText(q)]));
    _changed();
    await _run(turn);
  }

  /// The last question again, one tier up, as a new turn.
  Future<void> thinkHarder() async {
    final up = turns.lastOrNull?.tier.up;
    if (up == null || busy) return;
    await ask('Think harder about that.', tier: up, harder: true);
  }

  /// After an error: picks up from the history as it stands.
  Future<void> retry() async {
    final turn = turns.lastOrNull;
    if (turn == null || turn.error == null) return;
    turn
      ..error = null
      ..working = true;
    _changed();
    await _run(turn);
  }

  /// The screen's answer to an action card: what the tool returns.
  void settle(AiActionPart a, {required bool confirmed, Map<String, dynamic>? result}) {
    if (a.state != AiActionState.pending) return;
    a.state = confirmed ? AiActionState.confirmed : AiActionState.declined;
    a._done.complete(confirmed ? (result ?? const {'done': true}) : const {'declined': true});
    _changed();
  }

  Future<void> _run(AiTurn turn) async {
    final provider = providers[settings.provider];
    final key = await settings.apiKey();
    if (provider == null || key == null) {
      _finish(turn, error: const AiError(AiErrorKind.auth, 'No API key is saved.'));
      return;
    }
    final scopes = settings.scopes;
    for (var i = 0; i < maxRequests; i++) {
      turn.step = 'Thinking…';
      _changed();
      final AiReply reply;
      try {
        reply = await provider.send(
            AiRequest(tier: turn.model, system: config.system, tools: config.toolsFor(scopes), messages: List.of(_history)),
            key);
      } on AiError catch (e) {
        _finish(turn, error: e);
        return;
      }
      if (_disposed) return;
      _history.add(AiMessage(AiRole.assistant, reply.blocks));

      final calls = <AiToolCall>[];
      final results = <String, AiToolResult>{};
      for (final b in reply.blocks) {
        switch (b) {
          case AiText(:final text) when text.trim().isNotEmpty:
            turn.parts.add(AiTextPart(text));
          case AiToolCall():
            calls.add(b);
            final early = _place(b, turn, scopes);
            if (early != null) results[b.id] = early;
          default:
        }
      }
      _changed();

      switch (reply.stop) {
        case AiStop.end:
          _finish(turn);
          return;
        case AiStop.maxTokens:
          _finish(turn, note: 'The answer was cut off.');
          return;
        case AiStop.refused:
          _finish(turn, note: 'The model declined to answer this one.');
          return;
        case AiStop.toolCalls:
          if (calls.isEmpty) {
            _finish(turn);
            return;
          }
      }

      // Reads together; actions one at a time, in order, each waiting for the student.
      await Future.wait([
        for (final c in calls)
          if (!results.containsKey(c.id) && AiReadTools.names.contains(c.name))
            () async {
              turn.step = AiReadTools.step(c.name);
              _changed();
              results[c.id] = await _readTool(c);
            }(),
      ]);
      for (final part in turn.parts.whereType<AiActionPart>().where((a) => a.state == AiActionState.pending)) {
        turn.step = 'Waiting for you…';
        _changed();
        final call = calls.firstWhere((c) => identical(c.input, part.input));
        results[call.id] = AiToolResult(call.id, jsonEncode(await part._done.future));
        if (_disposed) return;
      }
      _history.add(AiMessage(AiRole.user, [
        for (final c in calls) results[c.id] ?? AiToolResult(c.id, 'Unknown tool ${c.name}.', isError: true),
      ]));
    }
    _finish(turn, note: 'Stopped after too many steps.');
  }

  /// Puts a widget or an action into the answer at its place. Returns the
  /// result now for a widget, an error, or a call that isn't allowed; null for
  /// a read tool or an action, which are answered later.
  AiToolResult? _place(AiToolCall c, AiTurn turn, Set<AiScope> scopes) {
    AiToolResult error(String m) => AiToolResult(c.id, m, isError: true);
    if (!config.knows(c.name)) return error('Unknown tool ${c.name}.');
    final scope = config.scopeOf(c.name);
    if (scope != null && !scopes.contains(scope)) return error('${c.name} is not allowed in Ask AI settings.');
    try {
      switch (c.name) {
        case 'show_widget':
          final kind = '${c.input['kind'] ?? ''}';
          if (!config.widgetKinds(scopes).contains(kind)) return error('Widget kind "$kind" is not available.');
          _checkWidget(kind, c.input);
          turn.parts.add(AiWidgetPart(kind, c.input));
          return AiToolResult(c.id, '{"shown":true}');
        case 'draft_mail':
          final to = c.input['to'];
          if (to is! List || to.isEmpty || to.any((x) => x is! String)) throw const AiToolError('to must list at least one address.');
          if (c.input['subject'] is! String || c.input['body'] is! String) throw const AiToolError('subject and body are required.');
          turn.parts.add(AiActionPart(c.name, c.input));
          return null;
        case 'mark_deadline_done':
          final d = _deadline('${c.input['deadline_id'] ?? ''}');
          if (d == null) throw const AiToolError('No deadline has that id; call get_deadlines for current ids.');
          if (c.input['done'] is! bool) throw const AiToolError('done must be true or false.');
          turn.parts.add(AiActionPart(c.name, c.input, deadline: d));
          return null;
      }
    } on AiToolError catch (e) {
      return error(e.message);
    }
    return null;
  }

  Deadline? _deadline(String id) =>
      (data.deadlines.data?.value ?? const <Deadline>[]).where((d) => AiReadTools.deadlineId(d) == id).firstOrNull;

  /// The deadlines a widget names, in its order; unknown ids left out.
  List<Deadline> deadlinesOf(List ids) => [for (final id in ids) ?_deadline('$id')];

  /// The courses a widget names, each matched loosely once.
  List<CourseAttendance> coursesOf(List names) {
    final all = data.attendance.data?.value ?? const <CourseAttendance>[];
    final out = <CourseAttendance>[];
    for (final n in names) {
      final c = courseFor('$n', all) ??
          all.where((a) => a.course.name.toLowerCase().contains('$n'.toLowerCase().trim())).firstOrNull;
      if (c != null && !out.contains(c)) out.add(c);
    }
    return out;
  }

  void _checkWidget(String kind, Map<String, dynamic> i) {
    List need(String field) {
      final v = i[field];
      if (v is! List || v.isEmpty) throw AiToolError('$kind needs a non-empty $field.');
      return v;
    }

    switch (kind) {
      case 'deadlines':
        final ids = need('ids');
        final unknown = [for (final id in ids) if (_deadline('$id') == null) id];
        if (unknown.isNotEmpty) throw AiToolError('Unknown deadline ids: ${unknown.join(', ')}. Use ids from get_deadlines.');
      case 'attendance':
        if (coursesOf(need('courses')).isEmpty) throw const AiToolError('No course matches; use names from get_attendance.');
      case 'schedule':
        if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch('${i['date'] ?? ''}')) throw const AiToolError('schedule needs date as YYYY-MM-DD.');
      case 'bar_chart':
        for (final b in need('bars')) {
          if (b is! Map || b['label'] is! String || b['value'] is! num) throw const AiToolError('Each bar needs a label and a numeric value.');
        }
      case 'table':
        need('columns');
        if (i['rows'] is! List || (i['rows'] as List).any((r) => r is! List)) throw const AiToolError('rows must be a list of lists.');
      case 'checklist':
        for (final x in need('items')) {
          if (x is! Map || x['text'] is! String) throw const AiToolError('Each item needs text.');
        }
    }
  }

  Future<AiToolResult> _readTool(AiToolCall c) async {
    try {
      return AiToolResult(c.id, await _read.run(c.name, c.input));
    } on AiToolError catch (e) {
      return AiToolResult(c.id, e.message, isError: true);
    } catch (e) {
      return AiToolResult(c.id, 'Failed: $e', isError: true);
    }
  }

  void _finish(AiTurn turn, {AiError? error, String? note}) {
    turn
      ..working = false
      ..step = null
      ..error = error
      ..note = note;
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    // Leaving with a card open counts as Cancel.
    for (final t in turns) {
      for (final a in t.parts.whereType<AiActionPart>()) {
        if (a.state == AiActionState.pending) {
          a.state = AiActionState.declined;
          a._done.complete(const {'declined': true});
        }
      }
    }
    super.dispose();
  }
}

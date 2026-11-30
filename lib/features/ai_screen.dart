import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../ai/anthropic.dart';
import '../ai/chat.dart';
import '../ai/config.dart';
import '../ai/settings.dart';
import '../ai/types.dart';
import '../data/app_data.dart';
import '../models/models.dart';
import '../ui/format/format.dart';
import '../ui/theme/status_colors.dart';
import 'ai_settings_screen.dart';
import 'ai_widgets.dart';
import 'common.dart';
import 'compose_screen.dart';

void openAi(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AiScreen()));

/// The providers the app can call, by id. A new source is one more entry.
Map<String, AiProvider> defaultAiProviders() => {AnthropicProvider.providerId: AnthropicProvider()};

/// Ask AI (docs/AI.md): a chat with the model about the student's own data.
/// The chat lives as long as this screen.
class AiScreen extends StatefulWidget {
  final Map<String, AiProvider>? providers; // tests pass a fake
  const AiScreen({super.key, this.providers});
  @override
  State<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends State<AiScreen> {
  late final AiChat _chat;
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _keyChecked = false;

  @override
  void initState() {
    super.initState();
    final settings = context.read<AiSettings>();
    _chat = AiChat(
      config: context.read<AiConfig>(),
      settings: settings,
      providers: widget.providers ?? defaultAiProviders(),
      data: context.read<AppData>(),
    )..addListener(_follow);
    settings.apiKey().then((_) {
      if (mounted) setState(() => _keyChecked = true);
    });
  }

  @override
  void dispose() {
    _chat.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Keeps the newest line in view while an answer grows.
  void _follow() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  void _send() {
    final q = _input.text.trim();
    if (q.isEmpty || _chat.busy) return;
    _input.clear();
    _chat.ask(q);
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AiSettings>();
    final ready = settings.acknowledged && settings.hasKey == true;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ask AI'),
        actions: [
          if (ready)
            IconButton(
              tooltip: 'New chat',
              icon: const Icon(Icons.add_comment_outlined),
              onPressed: _chat.busy || _chat.turns.isEmpty ? null : _chat.newChat,
            ),
          IconButton(
            tooltip: 'Ask AI settings',
            icon: const Icon(Icons.tune),
            onPressed: () => openAiSettings(context),
          ),
        ],
      ),
      body: !_keyChecked
          ? const SizedBox.shrink()
          : !ready
              ? _setup(context, settings)
              : Column(children: [
                  Expanded(child: _turns(context)),
                  _composer(context),
                ]),
    );
  }

  Widget _setup(BuildContext context, AiSettings s) {
    final t = Theme.of(context);
    return ListView(padding: const EdgeInsets.all(gutter), children: [
      Text('Experimental', style: t.textTheme.titleMedium),
      const SizedBox(height: 8),
      Text(
        'Ask AI answers questions about your classes, deadlines, attendance, grades and mail using your own '
        'Anthropic API key. Nothing is sent until you set it up.',
        style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant),
      ),
      const SizedBox(height: 16),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton(onPressed: () => openAiSettings(context), child: const Text('Set up Ask AI')),
      ),
    ]);
  }

  Widget _turns(BuildContext context) {
    final t = Theme.of(context);
    if (_chat.turns.isEmpty) {
      final scopes = context.read<AiSettings>().scopes;
      return Padding(
        padding: const EdgeInsets.all(gutter),
        child: Text(
          scopes.isEmpty
              ? 'Ask AI can see nothing yet. Choose what it may read in Ask AI settings.'
              : 'Ask about ${_allowed(scopes)}.',
          style: t.textTheme.bodyLarge?.copyWith(color: t.colorScheme.onSurfaceVariant),
        ),
      );
    }
    return ListView(controller: _scroll, padding: const EdgeInsets.only(bottom: 16), children: [
      for (final (i, turn) in _chat.turns.indexed) ...[
        if (i > 0) const Padding(padding: EdgeInsets.only(top: 8), child: Rule()),
        _TurnView(turn, _chat, last: i == _chat.turns.length - 1),
      ],
    ]);
  }

  static String _allowed(Set<AiScope> scopes) {
    final parts = [
      if (scopes.contains(AiScope.study)) 'your classes, deadlines, attendance and exams',
      if (scopes.contains(AiScope.grades)) 'your grades',
      if (scopes.contains(AiScope.mail)) 'your mail',
    ];
    if (parts.isEmpty) return 'anything; it can draft mail for you to check';
    return parts.length == 1 ? parts.first : '${parts.sublist(0, parts.length - 1).join(', ')} or ${parts.last}';
  }

  Widget _composer(BuildContext context) {
    final t = Theme.of(context);
    return SafeArea(
      top: false,
      child: DecoratedBox(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: t.colorScheme.outlineVariant))),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(gutter, 8, 8, 8),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: _input,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.send,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'Ask a question', isDense: true),
                onSubmitted: (_) => _send(),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Send',
              icon: const Icon(Icons.send_outlined),
              onPressed: _chat.busy ? null : _send,
            ),
          ]),
        ),
      ),
    );
  }
}

class _TurnView extends StatelessWidget {
  final AiTurn turn;
  final AiChat chat;
  final bool last;
  const _TurnView(this.turn, this.chat, {required this.last});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final muted = t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant);
    final textPad = const EdgeInsets.symmetric(horizontal: gutter, vertical: 4);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(gutter, 16, gutter, 8),
        child: Text(turn.harder ? 'Think harder' : turn.question, style: t.textTheme.titleMedium),
      ),
      for (final p in turn.parts)
        switch (p) {
          AiTextPart(:final text) => Padding(padding: textPad, child: AiMarkdown(text)),
          AiWidgetPart() => AiWidgetView(p, chat),
          AiActionPart() => _ActionView(p, chat),
        },
      if (turn.step case final step?)
        Padding(
          padding: const EdgeInsets.fromLTRB(gutter, 8, gutter, 0),
          child: Row(children: [
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Text(step, style: muted),
          ]),
        ),
      if (turn.note case final note?) Padding(padding: textPad, child: Text(note, style: muted)),
      if (turn.error case final e?) _error(context, e),
      if (!turn.working && turn.error == null)
        Padding(
          padding: const EdgeInsets.fromLTRB(gutter, 4, gutter - 8, 0),
          child: Row(children: [
            Text(turn.model.label, style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            const Spacer(),
            if (last && turn.tier.up != null) TextButton(onPressed: chat.thinkHarder, child: const Text('Think harder')),
          ]),
        ),
    ]);
  }

  Widget _error(BuildContext context, AiError e) {
    final text = switch (e.kind) {
      AiErrorKind.auth => 'Anthropic refused the API key.',
      AiErrorKind.rateLimit => 'Anthropic is limiting requests on this key right now.',
      AiErrorKind.server => 'Anthropic didn\'t answer.',
      AiErrorKind.network => 'Couldn\'t reach Anthropic. Check the connection.',
      AiErrorKind.badRequest => 'Anthropic turned down the request: ${e.message}',
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      StatusLine(Status.danger, text),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: gutter - 8),
        child: Row(children: [
          if (e.kind == AiErrorKind.auth)
            TextButton(onPressed: () => openAiSettings(context), child: const Text('Open settings'))
          else
            TextButton(onPressed: chat.retry, child: const Text('Retry')),
        ]),
      ),
    ]);
  }
}

/// An action waiting for Confirm (docs/AI.md, Actions).
class _ActionView extends StatelessWidget {
  final AiActionPart action;
  final AiChat chat;
  const _ActionView(this.action, this.chat);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final muted = t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant);
    final i = action.input;
    final pending = action.state == AiActionState.pending;
    final List<Widget> body;
    final String confirm;
    if (action.tool == 'draft_mail') {
      String list(Object? v) => v is List ? v.join(', ') : '';
      body = [
        Text('Draft mail', style: t.textTheme.titleSmall),
        const SizedBox(height: 6),
        Text('To: ${list(i['to'])}', style: muted),
        if (list(i['cc']).isNotEmpty) Text('Cc: ${list(i['cc'])}', style: muted),
        Text('Subject: ${i['subject']}', style: muted),
        const SizedBox(height: 8),
        Text('${i['body']}', style: t.textTheme.bodyMedium),
      ];
      confirm = 'Open in Mail';
    } else {
      final done = i['done'] == true;
      body = [
        Text('${done ? 'Mark done' : 'Mark not done'}: ${rowTitle(action.deadline!.title)}', style: t.textTheme.titleSmall),
        Text(action.deadline!.courseName, style: muted),
      ];
      confirm = done ? 'Mark done' : 'Mark not done';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Rule(),
        Padding(
          padding: const EdgeInsets.fromLTRB(gutter, 12, gutter, 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: body),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(gutter - 8, 0, gutter, 8),
          child: pending
              ? Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  TextButton(onPressed: () => chat.settle(action, confirmed: false), child: const Text('Cancel')),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: () => _confirm(context), child: Text(confirm)),
                ])
              : Padding(
                  padding: const EdgeInsets.only(left: 8, top: 4),
                  child: Text(
                    action.state == AiActionState.confirmed
                        ? (action.tool == 'draft_mail' ? 'Opened in Mail.' : 'Done.')
                        : 'Cancelled.',
                    style: muted,
                  ),
                ),
        ),
        const Rule(),
      ]),
    );
  }

  Future<void> _confirm(BuildContext context) async {
    final data = context.read<AppData>();
    final i = action.input;
    if (action.tool == 'mark_deadline_done') {
      final done = i['done'] == true;
      await data.markDeadlineDone(action.deadline!, done: done);
      chat.settle(action, confirmed: true, result: {'done': done});
      return;
    }
    List<String> list(Object? v) => v is List ? [for (final x in v) '$x'] : const [];
    final prefill = ComposePrefill(to: list(i['to']), cc: list(i['cc']), subject: '${i['subject']}', body: '${i['body']}');
    MailMessage? ref;
    final replyTo = i['reply_to_id'];
    if (replyTo is String && replyTo.isNotEmpty && context.read<AiSettings>().scopes.contains(AiScope.mail)) {
      try {
        ref = await data.mail.message(replyTo);
      } catch (_) {
        ref = null; // opens as a new message instead
      }
    }
    if (!context.mounted) return;
    openCompose(context, kind: ref == null ? ComposeKind.fresh : ComposeKind.reply, ref: ref, prefill: prefill);
    chat.settle(action, confirmed: true, result: {'opened_in_compose': true, if (ref != null) 'as_reply': true});
  }
}

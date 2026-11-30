import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inha_app/ai/anthropic.dart';
import 'package:inha_app/ai/chat.dart';
import 'package:inha_app/ai/config.dart';
import 'package:inha_app/ai/context.dart';
import 'package:inha_app/ai/settings.dart';
import 'package:inha_app/ai/tools.dart';
import 'package:inha_app/ai/types.dart';
import 'package:inha_app/app.dart';
import 'package:inha_app/data/app_data.dart';
import 'package:inha_app/features/ai_screen.dart';
import 'package:inha_app/models/models.dart';
import 'package:inha_app/services/edupage/timetable_api.dart' show CampusLesson;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

AiConfig readConfig() => AiConfig.parse(
      system: File('assets/ai/system.md').readAsStringSync(),
      tools: File('assets/ai/tools.json').readAsStringSync(),
      routing: File('assets/ai/routing.json').readAsStringSync(),
    );

/// Answers from a queue and keeps every request.
class FakeProvider implements AiProvider {
  final replies = <AiReply Function(AiRequest)>[];
  final requests = <AiRequest>[];
  AiError? error;
  @override
  String get id => AnthropicProvider.providerId;
  @override
  String get label => 'Fake';
  @override
  Future<AiReply> send(AiRequest request, String apiKey) async {
    requests.add(request);
    if (error != null) throw error!;
    return replies.removeAt(0)(request);
  }

  void say(String text) => replies.add((_) => AiReply([AiText(text)], AiStop.end, 'claude-haiku-5-5'));
  void call(String name, Map<String, dynamic> input, {String id = 'toolu_1', String? text}) => replies.add((_) =>
      AiReply([if (text != null) AiText(text), AiToolCall(id, name, input)], AiStop.toolCalls, 'claude-haiku-5-5'));
}

const ds = Course(id: 2622, name: 'Data Structures', code: 'SOC2010');
const physics = Course(id: 2615, name: 'Physics 1', code: 'SOC1030');

Future<(AppData, FakeMail)> loaded() async {
  final (data, eclass, timetable, _, mail) = await makeAppData(prefs: {'absenceLimits.v1': '{"${physics.id}": 4}'});
  final now = DateTime.now();
  timetable.lessonList = [
    for (var d = 1; d <= 7; d++)
      Lesson(weekday: d, start: '23:00', end: '23:59', subject: 'Data Structures', room: 'B-204', teacher: 'S. Lee', kind: 'Lecture'),
  ];
  eclass.courseList = [ds, physics];
  eclass.deadlines = [
    Deadline(title: 'Lab 5', courseName: 'Data Structures', kind: DeadlineKind.assignment, end: now.add(const Duration(hours: 30))),
    // Submitted 3 days ago: past the 2 days get_deadlines keeps finished items for.
    Deadline(title: 'Quiz 2', courseName: 'Physics 1', kind: DeadlineKind.quiz, end: now.add(const Duration(days: 5)),
        done: true, doneAt: now.subtract(const Duration(days: 3))),
    // Submitted yesterday: still listed.
    Deadline(title: 'Lab 4', courseName: 'Data Structures', kind: DeadlineKind.assignment, end: now.add(const Duration(days: 6)),
        done: true, doneAt: now.subtract(const Duration(days: 1))),
  ];
  eclass.attendanceById = {
    physics.id: CourseAttendance(course: physics, classes: [
      for (var i = 0; i < 4; i++)
        AttendanceEntry(date: now.subtract(Duration(days: 7 * i + 1)), label: '1Class', mark: AttendanceMark.absent),
    ]),
    ds.id: const CourseAttendance(course: ds),
  };
  mail.all = [mailHeader(0, unread: true), mailHeader(1)];
  mail.unread = 1;
  await Future.wait([data.refreshTimetable(), data.refreshEclass(), data.refreshMail()]);
  return (data, mail);
}

Future<AiSettings> readySettings({bool auto = false, List<String>? scopes}) async {
  FlutterSecureStorage.setMockInitialValues({'ai.anthropic.key': 'sk-ant-test'});
  final p = await SharedPreferences.getInstance();
  await p.setBool('ai.acknowledged', true);
  await p.setBool('ai.auto', auto);
  if (scopes != null) await p.setStringList('ai.scopes', scopes);
  return AiSettings(p);
}

void main() {
  final config = readConfig();

  group('routing', () {
    final cases = (jsonDecode(File('test/fixtures/ai_route_cases.json').readAsStringSync()) as List).cast<Map<String, dynamic>>();
    for (final c in cases) {
      test('"${c['q']}" -> ${c['tier']}', () {
        expect(config.route(c['q'] as String, c['prior'] as int).name, c['tier']);
      });
    }

    test('every tier names a model', () {
      final anthropic = config.providers['anthropic']!;
      expect({for (final t in AiTier.values) t: anthropic.tiers[t]!.model},
          {AiTier.fast: 'claude-haiku-5-5', AiTier.balanced: 'claude-sonnet-5-5', AiTier.deep: 'claude-opus-5-5'});
      expect(AiTier.fast.up, AiTier.balanced);
      expect(AiTier.deep.up, isNull);
    });
  });

  group('tools by scope', () {
    test('only the allowed tools go, widget kinds cut to match', () {
      final study = config.toolsFor({AiScope.study});
      expect(study.map((t) => t.name), ['get_schedule', 'get_deadlines', 'get_attendance', 'get_exams', 'search_timetable', 'show_widget']);
      final widget = study.last.schema['properties']['kind']['enum'] as List;
      expect(widget, ['deadlines', 'attendance', 'schedule', 'bar_chart', 'table', 'checklist']);

      final none = config.toolsFor({});
      expect(none.map((t) => t.name), ['show_widget']);
      expect(none.single.schema['properties']['kind']['enum'], ['bar_chart', 'table', 'checklist']);
      // The shared file is not changed by cutting.
      expect(config.toolsFor({AiScope.study}).last.schema['properties']['kind']['enum'], hasLength(6));
    });

    test('the same scopes give byte-identical tools, for the cache', () {
      String wire(Set<AiScope> s) => jsonEncode(AnthropicProvider.body(AiRequest(
          tier: config.providers['anthropic']!.tiers[AiTier.fast]!, system: config.system, tools: config.toolsFor(s), messages: const [])));
      expect(wire({AiScope.mail, AiScope.study}), wire({AiScope.study, AiScope.mail}));
    });
  });

  group('Anthropic wire format', () {
    final tiers = config.providers['anthropic']!.tiers;

    test('fallbacks and effort come from the tier', () {
      final fast = AnthropicProvider.body(AiRequest(tier: tiers[AiTier.fast]!, system: 's', tools: const [], messages: const []));
      expect(fast['model'], 'claude-haiku-5-5');
      expect(fast['output_config'], {'effort': 'low'});
      expect(fast.containsKey('fallbacks'), isFalse);
      expect(fast.containsKey('thinking'), isFalse);
      expect(fast.containsKey('tool_choice'), isFalse);
      expect(fast['cache_control'], {'type': 'ephemeral'});

      final deep = AnthropicProvider.body(AiRequest(tier: tiers[AiTier.deep]!, system: 's', tools: const [], messages: const []));
      expect(deep['fallbacks'], 'default');
      expect(deep['output_config'], {'effort': 'high'});
    });

    test('blocks round-trip; another provider\'s opaque blocks are dropped', () {
      final thinking = {'type': 'thinking', 'thinking': '', 'signature': 'abc'};
      final body = AnthropicProvider.body(AiRequest(tier: tiers[AiTier.fast]!, system: 's', tools: const [], messages: [
        const AiMessage(AiRole.user, [AiText('<app_context>x</app_context>'), AiText('Where is my next class?')]),
        AiMessage(AiRole.assistant, [
          AiOpaque('anthropic', thinking),
          const AiOpaque('other', {'type': 'reasoning'}),
          const AiToolCall('toolu_1', 'get_schedule', {'from': '2026-12-03', 'to': '2026-12-03'}),
        ]),
        const AiMessage(AiRole.user, [AiToolResult('toolu_1', 'nope', isError: true)]),
      ]));
      final messages = body['messages'] as List;
      expect(messages[1]['content'], [
        thinking,
        {'type': 'tool_use', 'id': 'toolu_1', 'name': 'get_schedule', 'input': {'from': '2026-12-03', 'to': '2026-12-03'}},
      ]);
      expect(messages[2]['content'], [
        {'type': 'tool_result', 'tool_use_id': 'toolu_1', 'content': 'nope', 'is_error': true}
      ]);
    });

    test('replies are read with their stop reason', () {
      final r = AnthropicProvider.reply({
        'model': 'claude-opus-5-5',
        'stop_reason': 'tool_use',
        'content': [
          {'type': 'thinking', 'thinking': '', 'signature': 's'},
          {'type': 'text', 'text': 'Checking.'},
          {'type': 'tool_use', 'id': 't1', 'name': 'get_deadlines', 'input': {}},
        ],
      });
      expect(r.stop, AiStop.toolCalls);
      expect(r.blocks[0], isA<AiOpaque>());
      expect((r.blocks[1] as AiText).text, 'Checking.');
      expect((r.blocks[2] as AiToolCall).name, 'get_deadlines');
      expect(AnthropicProvider.reply({'stop_reason': 'refusal', 'content': []}).stop, AiStop.refused);
      expect(AnthropicProvider.reply({'stop_reason': 'max_tokens', 'content': []}).stop, AiStop.maxTokens);
    });
  });

  group('context', () {
    test('says only what the scopes allow', () async {
      final (data, _) = await loaded();
      final now = DateTime.now();
      final study = appContext(data, {AiScope.study}, now);
      expect(study, startsWith('<app_context>\nNow: '));
      expect(study, contains('Next class: Data Structures, lecture, B-204'));
      expect(study, contains('Due in the next 3 days: 1 open, 0 overdue'));
      expect(study, contains('Absence limit reached: Physics 1 (4 of 4)'));
      expect(study, isNot(contains('Unread mail')));
      expect(study, isNot(contains('GPA')));
      final mail = appContext(data, {AiScope.mail}, now);
      expect(mail, contains('Unread mail: 1'));
      expect(mail, isNot(contains('Next class')));
    });
  });

  group('read tools', () {
    test('deadlines: open ones by default, with ids and statuses', () async {
      final (data, _) = await loaded();
      final tools = AiReadTools(data);
      final open = jsonDecode(await tools.run('get_deadlines', {})) as Map<String, dynamic>;
      expect([for (final d in open['deadlines']) d['title']], ['Lab 5', 'Lab 4']);
      expect(open['deadlines'][0]['status'], 'open');
      expect(open['deadlines'][0]['id'], startsWith('due:assignment:'));
      final all = jsonDecode(await tools.run('get_deadlines', {'include_done': true})) as Map<String, dynamic>;
      expect([for (final d in all['deadlines']) d['status']], ['open', 'submitted', 'submitted']);
    });

    test('attendance never guesses a limit', () async {
      final (data, _) = await loaded();
      final r = jsonDecode(await AiReadTools(data).run('get_attendance', {})) as Map<String, dynamic>;
      final byName = {for (final c in r['courses']) c['course']: c};
      expect(byName['Physics 1']['status'], 'at limit');
      expect(byName['Physics 1']['left'], 0);
      expect(byName['Data Structures']['limit'], isNull);
      expect(byName['Data Structures']['status'], 'no attendance record');
    });

    test('schedule checks its dates', () async {
      final (data, _) = await loaded();
      final tools = AiReadTools(data);
      expect(() => tools.run('get_schedule', {'from': '2026-12-10', 'to': '2026-12-01'}), throwsA(isA<AiToolError>()));
      expect(() => tools.run('get_schedule', {'from': '2026-12-01', 'to': '2026-12-31'}), throwsA(isA<AiToolError>()));
      final day = jsonDecode(await tools.run('get_schedule', {'from': '2026-12-03', 'to': '2026-12-03'}));
      expect(day['classes'][0], containsPair('start', '2026-12-03T23:00'));
    });

    test('the university timetable by room, time and group', () async {
      final (data, eclass, timetable, _, _) = await makeAppData();
      timetable.campusList = const [
        CampusLesson(Lesson(weekday: 2, start: '09:30', end: '11:00', subject: 'Multimedia Computing', room: 'B101 Conf', teacher: 'U.A.Minhaz'), ['ICE23-1']),
        CampusLesson(Lesson(weekday: 2, start: '11:00', end: '12:30', subject: 'Calculus 2', room: 'B101 Conf', teacher: 'D.Karimov'), ['CSE25-1', 'CSE25-2']),
        CampusLesson(Lesson(weekday: 2, start: '11:00', end: '12:30', subject: 'Physics 1', room: 'B204', teacher: 'S.Lee'), ['ICE25-3']),
        CampusLesson(Lesson(weekday: 3, start: '11:00', end: '12:30', subject: 'Calculus 2', room: 'B101 Conf', teacher: 'D.Karimov'), ['CSE25-1']),
      ];
      final tools = AiReadTools(data);
      // 2026-12-01 is a Tuesday.
      final now = jsonDecode(await tools.run('search_timetable', {'date': '2026-12-01', 'room': 'b101', 'at': '11:15'}));
      expect([for (final c in now['classes']) c['course']], ['Calculus 2']);
      expect(now['classes'][0]['groups'], ['CSE25-1', 'CSE25-2']);
      expect(now['classes'][0]['start'], '2026-12-01T11:00');
      final day = jsonDecode(await tools.run('search_timetable', {'date': '2026-12-01', 'room': 'B101'}));
      expect([for (final c in day['classes']) c['course']], ['Multimedia Computing', 'Calculus 2']);
      final group = jsonDecode(await tools.run('search_timetable', {'date': '2026-12-01', 'group': 'ice25'}));
      expect([for (final c in group['classes']) c['room']], ['B204']);
      expect(() => tools.run('search_timetable', {'date': '2026-12-01'}), throwsA(isA<AiToolError>()));
      // Fetched once, then kept for the session.
      await tools.run('search_timetable', {'date': '2026-12-02', 'teacher': 'karimov'});
      expect(timetable.campusCalls, 1);
      expect(eclass.logins, 0);
    });

    test('mail search and read', () async {
      final (data, mail) = await loaded();
      final r = jsonDecode(await AiReadTools(data).run('search_mail', {'query': 'Notice 1'}));
      expect([for (final m in r['messages']) m['id']], ['id1']);
      expect(mail.searches.single.$2, 'Notice 1');
    });
  });

  group('the loop', () {
    late AppData data;
    late FakeProvider provider;
    late AiChat chat;

    Future<void> setUpChat({List<String> scopes = const ['study']}) async {
      (data, _) = await loaded();
      provider = FakeProvider();
      chat = AiChat(config: config, settings: await readySettings(scopes: scopes), providers: {'anthropic': provider}, data: data);
    }

    test('a tool round, then the answer, on the routed model', () async {
      await setUpChat();
      provider
        ..call('get_deadlines', {}, text: 'Checking eClass.')
        ..say('**Lab 5** is due tomorrow.');
      await chat.ask("What's due tomorrow?");

      expect(provider.requests, hasLength(2));
      expect(provider.requests.first.tier.model, 'claude-haiku-5-5');
      final second = provider.requests.last.messages;
      expect(second.first.blocks.first, isA<AiText>());
      expect((second.first.blocks.first as AiText).text, startsWith('<app_context>'));
      final result = second.last.blocks.single as AiToolResult;
      expect(result.isError, isFalse);
      expect(result.content, contains('Lab 5'));

      final turn = chat.turns.single;
      expect(turn.working, isFalse);
      expect([for (final p in turn.parts) (p as AiTextPart).text], ['Checking eClass.', '**Lab 5** is due tomorrow.']);
    });

    test('a tool outside the scopes is refused, not run', () async {
      await setUpChat();
      provider
        ..call('get_grades', {})
        ..say('I can\'t see grades.');
      await chat.ask('What is my GPA?');
      final result = provider.requests.last.messages.last.blocks.single as AiToolResult;
      expect(result.isError, isTrue);
      expect(result.content, contains('not allowed'));
      expect(provider.requests.first.tools.map((t) => t.name), isNot(contains('get_grades')));
    });

    test('widgets are placed, and bad ones go back as errors', () async {
      await setUpChat();
      provider
        ..call('show_widget', {'kind': 'deadlines', 'ids': ['nope']}, id: 'a')
        ..call('show_widget', {'kind': 'bar_chart', 'title': 'Scores', 'bars': [{'label': 'Midterm', 'value': 31, 'max': 40}]}, id: 'b')
        ..say('Done.');
      await chat.ask('Compare my scores across all courses');
      final first = provider.requests[1].messages.last.blocks.single as AiToolResult;
      expect(first.isError, isTrue);
      expect(first.content, contains('Unknown deadline ids'));
      final second = provider.requests[2].messages.last.blocks.single as AiToolResult;
      expect(second.content, '{"shown":true}');
      expect(chat.turns.single.parts.whereType<AiWidgetPart>().map((w) => w.kind), ['bar_chart']);
      expect(chat.turns.single.tier, AiTier.balanced);
    });

    test('an action waits for the student, and Cancel says so', () async {
      await setUpChat(scopes: ['study', 'actions']);
      final lab = data.deadlines.data!.value.first;
      provider
        ..call('mark_deadline_done', {'deadline_id': AiReadTools.deadlineId(lab), 'done': true})
        ..say('Left it as it was.');
      final asked = chat.ask('Mark Lab 5 done, I handed it in on paper');
      await pumpEventQueue();
      final action = chat.turns.single.parts.whereType<AiActionPart>().single;
      expect(action.state, AiActionState.pending);
      expect(provider.requests, hasLength(1));
      chat.settle(action, confirmed: false);
      await asked;
      expect((provider.requests.last.messages.last.blocks.single as AiToolResult).content, '{"declined":true}');
      expect(data.prefs.dismissedDeadlines, isEmpty);
    });

    test('think harder asks one tier up; errors offer a retry', () async {
      await setUpChat();
      provider.say('Next class is at 23:00 in B-204.');
      await chat.ask('Where is my next class?');
      provider.error = const AiError(AiErrorKind.server, 'overloaded');
      await chat.thinkHarder();
      expect(chat.turns.last.tier, AiTier.balanced);
      expect(chat.turns.last.harder, isTrue);
      expect(chat.turns.last.error?.kind, AiErrorKind.server);
      provider
        ..error = null
        ..say('Still 23:00, B-204.');
      await chat.retry();
      expect(chat.turns.last.error, isNull);
      expect(provider.requests.last.tier.model, 'claude-sonnet-5-5');
    });

    test('a refusal ends the turn with a note', () async {
      await setUpChat();
      provider.replies.add((_) => const AiReply([], AiStop.refused, 'claude-haiku-5-5'));
      await chat.ask('thanks!');
      expect(chat.turns.single.note, 'The model declined to answer this one.');
      expect(chat.busy, isFalse);
    });
  });

  group('screen', () {
    testWidgets('asks, shows the answer, its widget and the model', (tester) async {
      final (data, _) = await tester.runAsync(loaded) ?? (throw StateError('not loaded'));
      final settings = (await tester.runAsync(() => readySettings()))!;
      final provider = FakeProvider()
        ..call('show_widget', {'kind': 'checklist', 'title': 'This week', 'items': [{'text': 'Finish Lab 5'}]})
        ..say('Start with **Lab 5**.');
      tester.view.physicalSize = const Size(412 * 3, 915 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: data),
          Provider.value(value: config),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(theme: InhaApp.light, home: AiScreen(providers: {'anthropic': provider})),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Ask about your classes, deadlines, attendance and exams.'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'What should I do first?');
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();
      expect(find.text('What should I do first?'), findsOneWidget);
      expect(find.text('This week'), findsOneWidget);
      expect(find.text('Finish Lab 5'), findsOneWidget);
      expect(find.textContaining('Start with'), findsOneWidget);
      // "should i" is one deep stem: Sonnet, with Opus a tap away.
      expect(find.text('Sonnet'), findsOneWidget);
      expect(find.text('Think harder'), findsOneWidget);
    });

    testWidgets('without a key it offers setup, not a chat', (tester) async {
      final (data, _) = await tester.runAsync(loaded) ?? (throw StateError('not loaded'));
      FlutterSecureStorage.setMockInitialValues({});
      final settings = AiSettings(await SharedPreferences.getInstance());
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: data),
          Provider.value(value: config),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(theme: InhaApp.light, home: const AiScreen()),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Set up Ask AI'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });
  });
}

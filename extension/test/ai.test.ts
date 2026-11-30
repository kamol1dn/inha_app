// Ask AI (docs/AI.md): the shared routing cases, the tool list per scope, the
// tools' answers, the loop against a scripted provider, the Anthropic request
// body, and the worker's key and request through a fake api.anthropic.com.

import { beforeEach, describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { fixture } from './setup.ts';
import { browser, installFakeBrowser, rpc, settle } from './fake_browser.ts';
import type { CourseAttendance, Deadline, Lesson } from '../src/core/models.ts';
import { defaultAiSettings, defaultSettings, type AiScope, type Snapshot } from '../src/core/store.ts';
import { allowedScopes, route, toolsFor, widgetKindsFor } from '../src/ai/contract.ts';
import { appContext } from '../src/ai/context.ts';
import { Chat, maxRequests, thinkHarderText, type ChatDeps } from '../src/ai/chat.ts';
import { proposeAction, runRead, type ToolEnv } from '../src/ai/tools.ts';
import { body, fromContent, toMessages } from '../src/services/ai/anthropic.ts';
import type { AiReply, AiRequest, AiSendResult } from '../src/services/ai/types.ts';
import { reminderStem } from '../src/data/status.ts';

installFakeBrowser();
await import('../src/background/index.ts');
await settle();

// Tue 10 Nov 2026, 10:00 local.
const now = new Date(2026, 10, 10, 10, 0).getTime();
const at = (d: number, h: number, m = 0) => new Date(2026, 10, d, h, m).getTime();
const cached = <T,>(value: T) => ({ value, fetchedAt: now - 60e3 });

const course = { id: 2622, name: 'Data Structures', code: 'SOC2010', professor: 'Dr. Kim' };
const lessons: Lesson[] = [
  { weekday: 2, start: '11:00', end: '12:30', subject: 'Data Structures', room: 'B-204', teacher: 'Dr. Kim', kind: 'Lecture' },
  { weekday: 3, start: '09:00', end: '10:30', subject: 'Physics 1', room: 'A-301', teacher: 'Dr. Lee', kind: 'Lab' },
];
const lab: Deadline = { title: 'Lab 5 report', courseName: 'Data Structures', courseId: 2622, kind: 'assignment', start: null, end: at(11, 23, 59), moduleId: 901, moduleType: 'assign', done: false, doneAt: null };
const quiz: Deadline = { title: 'Quiz 3', courseName: 'Data Structures', courseId: 2622, kind: 'quiz', start: at(9, 9), end: at(9, 18), moduleId: 902, moduleType: 'quiz', done: false, doneAt: null };
const handedIn: Deadline = { ...lab, title: 'Lab 4 report', end: at(3, 23, 59), moduleId: 903, done: true, doneAt: at(3, 20) };
const attendance: CourseAttendance[] = [
  {
    course,
    classes: [
      { date: '2026-10-06', label: '1Class', mark: 'absent' },
      { date: '2026-10-13', label: '2Class', mark: 'late' },
      { date: '2026-10-20', label: '3Class', mark: 'absent' },
    ],
    vods: [{ week: 1, title: 'Week 1 lecture', lengthSec: 3000, percent: 100 }, { week: 2, title: 'Week 2 lecture', lengthSec: 3000, percent: 40 }],
  },
];

const snap = (over: Partial<Snapshot> = {}): Snapshot => ({
  settings: { ...defaultSettings, absenceLimits: { 2622: 2 } },
  cache: { lessons: cached(lessons), deadlines: cached([lab, quiz, handedIn]), attendance: cached(attendance), mailUnread: cached(3) },
  state: {},
  logins: {},
  rejectedLogins: [],
  aiKeys: [],
  ...over,
});

const env = (s = snap(), calls: unknown[][] = []): ToolEnv => ({
  snap: async () => s,
  now: () => now,
  call: (async (method: string, ...args: unknown[]) => {
    calls.push([method, ...args]);
    if (method === 'mailSearch' || method === 'mailFolder')
      return [{ id: 'AAMk1', from: 'Dr. Kim', to: 'Student', subject: 'Lab 5', preview: 'x'.repeat(300), received: at(9, 14), unread: true, hasAttachments: false }];
    if (method === 'timetableCampus')
      return {
        fetchedAt: at(8, 0),
        lessons: [
          { lesson: { weekday: 2, start: '09:30', end: '11:00', subject: 'Multimedia Computing', room: 'B101 Conf', teacher: 'U.A.Minhaz', kind: '' }, groups: ['ICE23-1'] },
          { lesson: { weekday: 2, start: '11:00', end: '12:30', subject: 'Calculus 2', room: 'B101 Conf', teacher: 'D.Karimov', kind: '' }, groups: ['CSE25-1', 'CSE25-2'] },
          { lesson: { weekday: 2, start: '11:00', end: '12:30', subject: 'Physics 1', room: 'B204', teacher: 'S.Lee', kind: '' }, groups: ['ICE25-3'] },
          { lesson: { weekday: 3, start: '11:00', end: '12:30', subject: 'Calculus 2', room: 'B101 Conf', teacher: 'D.Karimov', kind: '' }, groups: ['CSE25-1'] },
        ],
      };
    if (method === 'mailMessage')
      return { id: 'AAMk1', changeKey: 'ck', from: 'Dr. Kim', fromAddress: 'kim@inha.uz', subject: 'Lab 5', received: at(9, 14), unread: true, body: 'y'.repeat(25000), attachments: [{ id: 'a', name: 'lab5.pdf', size: 1 }], to: [], cc: [], bcc: [], receivedBy: '', isDraft: false };
    throw new Error(`unexpected ${method}`);
  }) as ToolEnv['call'],
});

const parse = async (p: Promise<{ content: string; isError: boolean }>) => {
  const o = await p;
  assert.equal(o.isError, false, o.content);
  return JSON.parse(o.content);
};

describe('routing', () => {
  test('every shared case routes to its tier', () => {
    for (const c of JSON.parse(fixture('ai_route_cases.json')) as { q: string; prior: number; tier: string }[]) {
      assert.equal(route(c.q, c.prior), c.tier, c.q);
    }
  });
});

describe('the tools per scope', () => {
  test('only the scopes on send their tools, and show_widget only their kinds', () => {
    const names = (scopes: AiScope[]) => toolsFor(scopes).map((t) => t.name);
    assert.deepEqual(names([]), ['show_widget']);
    assert.deepEqual(names(['study']), ['get_schedule', 'get_deadlines', 'get_attendance', 'get_exams', 'search_timetable', 'show_widget']);
    assert.ok(!names(['study', 'grades']).includes('search_mail'));
    assert.deepEqual(names(['actions']), ['draft_mail', 'mark_deadline_done', 'show_widget']);
    const kinds = (scopes: AiScope[]) => (toolsFor(scopes).find((t) => t.name === 'show_widget')!.schema.properties as { kind: { enum: string[] } }).kind.enum;
    assert.deepEqual(kinds([]), ['bar_chart', 'table', 'checklist']);
    assert.deepEqual(kinds(['study']), ['deadlines', 'attendance', 'schedule', 'bar_chart', 'table', 'checklist']);
    assert.ok(toolsFor(['study']).every((t) => !('scope' in t)));
  });

  test('Auto is every scope; Custom the ticked ones in a fixed order', () => {
    assert.deepEqual(allowedScopes({ ...defaultAiSettings, mode: 'auto', scopes: [] }), ['study', 'grades', 'mail', 'actions']);
    assert.deepEqual(allowedScopes({ ...defaultAiSettings, mode: 'custom', scopes: ['mail', 'study'] }), ['study', 'mail']);
    assert.deepEqual(defaultAiSettings.scopes, ['study']);
    assert.deepEqual(widgetKindsFor(['grades']), ['bar_chart', 'table', 'checklist']);
  });

  test('the same scopes give the same tools, byte for byte, so the prefix caches', () => {
    assert.equal(JSON.stringify(toolsFor(['study', 'mail'])), JSON.stringify(toolsFor(['study', 'mail'])));
  });
});

describe('the context', () => {
  test('lines only for the scopes on', () => {
    const study = appContext(snap(), ['study'], now);
    assert.match(study, /^<app_context>\nNow: Tue 10 Nov 2026, 10:00 \(/);
    assert.match(study, /Allowed: study\n/);
    assert.match(study, /Next class: Data Structures, Lecture, B-204, 11:00–12:30 \(today\)/);
    assert.match(study, /Due in the next 3 days: 1 open, 1 overdue/);
    assert.match(study, /Absence limit reached: Data Structures \(2 of 2\)/);
    assert.doesNotMatch(study, /GPA|Unread/);
    const all = appContext(snap(), ['study', 'grades', 'mail'], now);
    assert.match(all, /GPA: not loaded yet/);
    assert.match(all, /Unread mail: 3/);
    assert.match(appContext(snap(), [], now), /Allowed: nothing\n<\/app_context>$/);
  });
});

describe('the read tools', () => {
  test('get_schedule: classes by date, with checks on the span', async () => {
    const r = await parse(runRead('get_schedule', { from: '2026-11-10', to: '2026-11-11' }, ['study'], env()));
    assert.deepEqual(r.classes, [
      { date: '2026-11-10', course: 'Data Structures', kind: 'Lecture', room: 'B-204', teacher: 'Dr. Kim', start: '2026-11-10T11:00', end: '2026-11-10T12:30' },
      { date: '2026-11-11', course: 'Physics 1', kind: 'Lab', room: 'A-301', teacher: 'Dr. Lee', start: '2026-11-11T09:00', end: '2026-11-11T10:30' },
    ]);
    assert.equal((await runRead('get_schedule', { from: '2026-11-11', to: '2026-11-10' }, ['study'], env())).isError, true);
    assert.equal((await runRead('get_schedule', { from: '2026-11-01', to: '2026-11-30' }, ['study'], env())).isError, true);
    assert.equal((await runRead('get_schedule', { from: '2026-02-30', to: '2026-03-01' }, ['study'], env())).isError, true);
  });

  test('get_deadlines: ids are the dismissal key, finished ones only on request', async () => {
    const r = await parse(runRead('get_deadlines', {}, ['study'], env()));
    assert.deepEqual(r.deadlines.map((d: { title: string; status: string }) => [d.title, d.status]), [['Quiz 3', 'overdue'], ['Lab 5 report', 'open']]);
    assert.equal(r.deadlines[1].id, reminderStem(lab));
    assert.equal(r.deadlines[1].due, '2026-11-11T23:59');
    const all = await parse(runRead('get_deadlines', { include_done: true }, ['study'], env()));
    assert.deepEqual(all.deadlines.map((d: { status: string }) => d.status), ['submitted', 'overdue', 'open']);
  });

  test('get_attendance: counts against the limit the student set', async () => {
    const r = await parse(runRead('get_attendance', { course: 'data' }, ['study'], env()));
    assert.deepEqual(r.courses, [{ course: 'Data Structures', absences: 2, lates: 1, limit: 2, left: 0, status: 'at limit', vods_watched: 1, vods_total: 2 }]);
  });

  test('a tool whose scope is off is refused, whatever the model asks', async () => {
    const o = await runRead('get_grades', {}, ['study'], env());
    assert.deepEqual(o, { content: 'Not allowed in Ask AI settings.', isError: true });
    assert.equal((await runRead('show_widget', { kind: 'deadlines', ids: [reminderStem(lab)] }, [], env())).isError, true);
    assert.equal((await runRead('no_such_tool', {}, ['study'], env())).isError, true);
  });

  test('the university timetable by room, time and group', async () => {
    // 2026-12-01 is a Tuesday.
    const now = await parse(runRead('search_timetable', { date: '2026-12-01', room: 'b101', at: '11:15' }, ['study'], env()));
    assert.deepEqual(now.classes.map((c: { course: string }) => c.course), ['Calculus 2']);
    assert.deepEqual(now.classes[0].groups, ['CSE25-1', 'CSE25-2']);
    assert.equal(now.classes[0].start, '2026-12-01T11:00');
    const day = await parse(runRead('search_timetable', { date: '2026-12-01', room: 'B101' }, ['study'], env()));
    assert.deepEqual(day.classes.map((c: { course: string }) => c.course), ['Multimedia Computing', 'Calculus 2']);
    const group = await parse(runRead('search_timetable', { date: '2026-12-01', group: 'ice25' }, ['study'], env()));
    assert.deepEqual(group.classes.map((c: { room: string }) => c.room), ['B204']);
    assert.equal((await runRead('search_timetable', { date: '2026-12-01' }, ['study'], env())).isError, true);
    assert.equal((await runRead('search_timetable', { date: '2026-12-01', room: 'B101' }, ['grades'], env())).isError, true);
  });

  test('mail: previews cut to 200, bodies to 20000 and said so', async () => {
    const calls: unknown[][] = [];
    const found = await parse(runRead('search_mail', { query: 'lab' }, ['mail'], env(snap(), calls)));
    assert.equal(found.messages[0].preview.length, 200);
    assert.deepEqual(calls[0], ['mailSearch', 'inbox', 'lab', 0]);
    const m = await parse(runRead('read_mail', { id: 'AAMk1' }, ['mail'], env(snap(), calls)));
    assert.equal(m.body.length, 20000);
    assert.equal(m.truncated, true);
    assert.equal(m.from, 'Dr. Kim <kim@inha.uz>');
    assert.deepEqual(m.attachments, ['lab5.pdf']);
  });

  test('show_widget checks its ids and fields, so the model can fix the call', async () => {
    assert.deepEqual(await parse(runRead('show_widget', { kind: 'deadlines', ids: [reminderStem(lab)] }, ['study'], env())), { shown: true });
    assert.match((await runRead('show_widget', { kind: 'deadlines', ids: ['due:nope'] }, ['study'], env())).content, /Unknown deadline ids: due:nope/);
    assert.equal((await runRead('show_widget', { kind: 'bar_chart', bars: [{ label: 'Quiz', value: 'x' }] }, [], env())).isError, true);
    assert.deepEqual(await parse(runRead('show_widget', { kind: 'checklist', title: 'Plan', items: [{ text: 'Read ch. 4' }] }, [], env())), { shown: true });
  });

  test('actions: proposals read their input; a reply needs mail allowed', () => {
    const p = proposeAction('draft_mail', { to: ['kim@inha.uz'], subject: 'Lab 5', body: 'Hello', reply_to_id: 'AAMk1' }, snap(), ['actions']);
    assert.ok(typeof p !== 'string' && p.kind === 'draft_mail' && p.draft.replyToId === null);
    const withMail = proposeAction('draft_mail', { to: ['kim@inha.uz'], subject: 'Lab 5', body: 'Hello', reply_to_id: 'AAMk1' }, snap(), ['mail', 'actions']);
    assert.ok(typeof withMail !== 'string' && withMail.kind === 'draft_mail' && withMail.draft.replyToId === 'AAMk1');
    assert.match(proposeAction('mark_deadline_done', { deadline_id: 'due:x', done: true }, snap(), ['actions']) as string, /Unknown deadline id/);
  });
});

// ---- The loop, against a scripted provider ----

const text = (t: string) => ({ type: 'text' as const, text: t });
const callOf = (id: string, name: string, input: Record<string, unknown> = {}) => ({ type: 'toolCall' as const, id, name, input });
const reply = (blocks: AiReply['blocks'], stop: AiReply['stop'] = 'end', model = 'claude-haiku-5-5'): AiSendResult => ({ reply: { blocks, stop, model } });

function scripted(answers: (AiSendResult | ((req: AiRequest) => AiSendResult))[], over: Partial<ChatDeps> = {}) {
  const seen: AiRequest[] = [];
  const acted: unknown[] = [];
  const chat = new Chat({
    provider: () => 'anthropic',
    scopes: () => ['study', 'actions'],
    system: 'SYSTEM',
    send: async (_, req) => {
      seen.push(structuredClone(req));
      const a = answers.shift();
      if (!a) throw new Error('no more answers');
      return typeof a === 'function' ? a(req) : a;
    },
    env: env(),
    act: async (p) => {
      acted.push(p);
      return { done: true };
    },
    ...over,
  });
  return { chat, seen, acted };
}

describe('the loop', () => {
  test('tool calls run, and every result goes back in one message, in order', async () => {
    const { chat, seen } = scripted([
      reply([text('Checking.'), callOf('t1', 'get_deadlines'), callOf('t2', 'get_attendance'), callOf('t3', 'show_widget', { kind: 'deadlines', ids: [reminderStem(lab)] })], 'toolCalls'),
      reply([text('**Lab 5 report** is due tomorrow at 23:59.')]),
    ]);
    await chat.ask("What's due?", 'auto');
    assert.equal(seen.length, 2);
    assert.equal(seen[0].tier.model, 'claude-haiku-5-5'); // routed fast
    assert.equal(seen[0].system, 'SYSTEM');
    const first = seen[0].messages[0];
    assert.equal(first.role, 'user');
    assert.match((first.blocks[0] as { text: string }).text, /^<app_context>/);
    assert.equal((first.blocks[1] as { text: string }).text, "What's due?");
    const results = seen[1].messages[2];
    assert.equal(results.role, 'user');
    assert.deepEqual(results.blocks.map((b) => (b as { callId: string }).callId), ['t1', 't2', 't3']);
    const turn = chat.turns[0];
    assert.deepEqual(turn.parts.map((p) => p.kind), ['text', 'widget', 'text']);
    assert.equal(turn.done, true);
    assert.equal(turn.label, 'Haiku');
  });

  test('an action waits for the student; Cancel answers declined', async () => {
    const { chat, seen, acted } = scripted([
      reply([callOf('a1', 'mark_deadline_done', { deadline_id: reminderStem(lab), done: true })], 'toolCalls'),
      reply([text('Left as it is.')]),
    ]);
    const asked = chat.ask('Mark the lab done', 'balanced');
    await settle();
    const card = chat.turns[0].parts.find((p) => p.kind === 'action');
    assert.ok(card && card.kind === 'action' && card.state === 'pending');
    assert.equal(chat.busy, true);
    chat.declinePending();
    await asked;
    assert.equal(acted.length, 0);
    assert.deepEqual(seen[1].messages[2].blocks[0], { type: 'toolResult', callId: 'a1', content: '{"declined":true}', isError: false });
    assert.equal(seen[0].tier.model, 'claude-sonnet-5-5');
  });

  test('Confirm carries the action out and tells the model', async () => {
    const { chat, seen, acted } = scripted([reply([callOf('a1', 'mark_deadline_done', { deadline_id: reminderStem(lab), done: true })], 'toolCalls'), reply([text('Done.')])]);
    const asked = chat.ask('Mark the lab done', 'auto');
    await settle();
    const card = chat.turns[0].parts.find((p) => p.kind === 'action')!;
    chat.answer((card as { key: string }).key, true);
    await asked;
    assert.equal(acted.length, 1);
    assert.equal((seen[1].messages[2].blocks[0] as { content: string }).content, '{"done":true}');
  });

  test('a refusal and a cut-off answer say so', async () => {
    const { chat } = scripted([reply([], 'refused'), reply([text('Part')], 'maxTokens')]);
    await chat.ask('x', 'fast');
    assert.equal(chat.turns[0].note, 'The model declined to answer this one.');
    await chat.ask('y', 'fast');
    assert.equal(chat.turns[1].note, 'The answer was cut off.');
  });

  test(`at most ${maxRequests} requests a question`, async () => {
    const loop = () => reply([callOf(`t${Math.random()}`, 'get_exams')], 'toolCalls');
    const { chat, seen } = scripted(Array.from({ length: 12 }, () => loop));
    await chat.ask('x', 'fast');
    assert.equal(seen.length, maxRequests);
    assert.equal(chat.turns[0].note, 'Stopped after too many steps.');
    // The next question first answers what was left hanging, so the history stays valid.
    const { chat: c2, seen: s2 } = scripted([reply([callOf('h1', 'get_exams')], 'maxTokens'), reply([text('ok')])]);
    await c2.ask('x', 'fast');
    await c2.ask('y', 'fast');
    assert.deepEqual(s2[1].messages[2].blocks[0], { type: 'toolResult', callId: 'h1', content: 'Not run.', isError: true });
  });

  test('an error keeps the question for Retry; a new question drops it', async () => {
    const { chat, seen } = scripted([{ error: { kind: 'network', message: 'offline' } }, reply([text('Back.')]), { error: { kind: 'auth', message: 'bad' } }, reply([text('z')])]);
    await chat.ask('first', 'fast');
    assert.equal(chat.turns[0].error?.kind, 'network');
    assert.equal(chat.busy, false);
    await chat.retry();
    assert.equal(chat.turns[0].done, true);
    assert.equal(seen[1].messages.length, 1);
    await chat.ask('second', 'fast');
    assert.equal(chat.turns[1].error?.kind, 'auth');
    await chat.ask('third', 'fast');
    assert.deepEqual(chat.turns.map((t) => t.question), ['first', 'third']);
    assert.equal(seen[3].messages.length, 3); // first's two, then third: second left nothing
  });

  test('Think harder asks again one tier up, with the answer in the history', async () => {
    const { chat, seen } = scripted([reply([text('a')]), reply([text('b')], 'end', 'claude-sonnet-5-5'), reply([text('c')], 'end', 'claude-opus-5-5')]);
    await chat.ask('Where is my next class?', 'auto');
    assert.equal(chat.canThinkHarder, true);
    await chat.thinkHarder();
    assert.equal(chat.turns[1].question, thinkHarderText);
    assert.equal(seen[1].tier.model, 'claude-sonnet-5-5');
    assert.equal(seen[1].messages.length, 3);
    await chat.thinkHarder();
    assert.equal(seen[2].tier.model, 'claude-opus-5-5');
    assert.equal(chat.turns[2].label, 'Opus');
    assert.equal(chat.canThinkHarder, false);
  });

  test('New chat forgets everything, even a request still on its way', async () => {
    let release!: () => void;
    const gate = new Promise<void>((r) => (release = r));
    const { chat } = scripted([], {
      send: async () => {
        await gate;
        return reply([text('late')]);
      },
    });
    const asked = chat.ask('x', 'fast');
    await settle();
    chat.reset();
    release();
    await asked;
    assert.deepEqual(chat.turns, []);
    assert.deepEqual(chat.messages, []);
  });
});

// ---- Anthropic ----

describe('the Anthropic request', () => {
  const req = (options: Record<string, unknown>): AiRequest => ({
    tier: { model: 'claude-sonnet-5-5', options },
    system: 'SYSTEM',
    tools: toolsFor(['study']),
    messages: [
      { role: 'user', blocks: [text('q')] },
      { role: 'assistant', blocks: [{ type: 'opaque', provider: 'anthropic', raw: { type: 'thinking', thinking: '', signature: 'sig' } }, { type: 'opaque', provider: 'other', raw: { x: 1 } }, ...fromContent([{ type: 'tool_use', id: 'tu1', name: 'get_exams', input: {}, caller: { type: 'direct' } } as never])] },
      { role: 'user', blocks: [{ type: 'toolResult', callId: 'tu1', content: '{}', isError: false }] },
    ],
  });

  test('fallbacks and their beta only on tiers that have them; effort from the tier', () => {
    const b = body(req({ effort: 'medium', fallbacks: true }));
    assert.equal(b.fallbacks, 'default');
    assert.deepEqual(b.betas, ['server-side-fallback-2026-07-01']);
    assert.deepEqual(b.output_config, { effort: 'medium' });
    assert.deepEqual(b.cache_control, { type: 'ephemeral' });
    assert.equal(b.max_tokens, 16000);
    assert.ok(!('thinking' in b) && !('tool_choice' in b) && !('temperature' in b));
    const fast = body(req({ effort: 'low', fallbacks: false }));
    assert.ok(!('fallbacks' in fast) && !('betas' in fast));
    assert.deepEqual(Object.keys(b.tools[0] as object).sort(), ['description', 'input_schema', 'name']);
  });

  test('its own blocks go back as they came; another provider’s are dropped', () => {
    const m = toMessages(req({}).messages);
    assert.deepEqual(m[1].content, [
      { type: 'thinking', thinking: '', signature: 'sig' },
      { type: 'tool_use', id: 'tu1', name: 'get_exams', input: {}, caller: { type: 'direct' } },
    ]);
    assert.deepEqual(m[2].content, [{ type: 'tool_result', tool_use_id: 'tu1', content: '{}' }]);
  });
});

describe('the worker', () => {
  beforeEach(() => browser.requests.length = 0);

  test('the key is sealed in the vault, never in the snapshot or plain storage', async () => {
    await rpc('aiSaveKey', ['anthropic', ' sk-ant-test-123 ']);
    const stored = JSON.stringify(browser.local.data);
    assert.ok(!stored.includes('sk-ant-test-123'));
    const { readSnapshot } = await import('../src/core/store.ts');
    assert.deepEqual((await readSnapshot()).aiKeys, ['anthropic']);
    await assert.rejects(rpc('aiSaveKey', ['nobody', 'k']));
  });

  test('aiSend posts to Anthropic with the key and answers neutral blocks', async () => {
    await rpc('aiSaveKey', ['anthropic', 'sk-ant-test-123']);
    browser.route = async () => {
      return {
        status: 200,
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ id: 'msg_1', type: 'message', role: 'assistant', model: 'claude-opus-5-5', content: [{ type: 'thinking', thinking: '', signature: 's' }, { type: 'text', text: 'Hi' }], stop_reason: 'end_turn', stop_sequence: null, usage: { input_tokens: 1, output_tokens: 1 } }),
      };
    };
    const res = await rpc<AiSendResult>('aiSend', ['anthropic', { tier: { model: 'claude-opus-5-5', options: { effort: 'high', fallbacks: true } }, system: 'S', tools: [], messages: [{ role: 'user', blocks: [text('q')] }] }]);
    assert.ok('reply' in res, JSON.stringify(res));
    assert.equal(res.reply.stop, 'end');
    assert.equal(res.reply.model, 'claude-opus-5-5');
    assert.deepEqual(res.reply.blocks.map((b) => b.type), ['opaque', 'text']);
    const sent = browser.requests.find((r) => r.url.startsWith('https://api.anthropic.com/'))!;
    assert.equal(sent.url, 'https://api.anthropic.com/v1/messages');
    // SDK 1.x sends an API key as a bearer token (API version 2026-10-21).
    assert.equal(sent.headers.authorization, 'Bearer sk-ant-test-123');
    assert.equal(sent.headers['anthropic-version'], '2026-10-21');
    assert.equal(sent.headers['anthropic-beta'], 'server-side-fallback-2026-07-01');
    assert.equal(sent.headers['anthropic-dangerous-direct-browser-access'], 'true');
    const posted = JSON.parse(sent.body);
    assert.equal(posted.fallbacks, 'default');
    assert.ok(!('betas' in posted));
  });

  test('errors come back as their kind', async () => {
    await rpc('aiSaveKey', ['anthropic', 'sk-ant-test-123']);
    const tryStatus = async (status: number) => {
      browser.route = async () => ({ status, headers: { 'content-type': 'application/json', 'x-should-retry': 'false' }, body: JSON.stringify({ type: 'error', error: { type: 'x', message: 'nope' } }) });
      const res = await rpc<AiSendResult>('aiSend', ['anthropic', { tier: { model: 'claude-haiku-5-5', options: {} }, system: 'S', tools: [], messages: [{ role: 'user', blocks: [text('q')] }] }]);
      return 'error' in res ? res.error : null;
    };
    assert.deepEqual(await tryStatus(401), { kind: 'auth', message: 'nope' });
    assert.equal((await tryStatus(429))?.kind, 'rateLimit');
    assert.equal((await tryStatus(400))?.kind, 'badRequest');
    assert.equal((await tryStatus(500))?.kind, 'server');
    await rpc('aiClearKey', ['anthropic']);
    const none = await rpc<AiSendResult>('aiSend', ['anthropic', { tier: { model: 'm', options: {} }, system: 'S', tools: [], messages: [] }]);
    assert.deepEqual(none, { error: { kind: 'auth', message: 'No API key saved' } });
  });
});

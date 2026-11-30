// What each Ask AI tool answers (docs/AI.md, Tools), from the snapshot the
// worker keeps and, for mail, through the worker. Compact JSON, internal
// fields left out, times as local ISO without offset.

import type { CourseAttendance, Deadline, MailFolder, MailHeader } from '../core/models.ts';
import { isGraded, termGpa } from '../core/models.ts';
import type { Api } from '../core/rpc.ts';
import type { AiScope, Snapshot } from '../core/store.ts';
import { examRoom, periodName, sittingsLine } from '../data/exams.ts';
import { DAY, dayKey, fromDayKey, rowTitle } from '../data/format.ts';
import { CourseScore } from '../data/scores.ts';
import { AbsenceState, courseFor, isDue, markedDone, reminderStem, vodFor } from '../data/status.ts';
import { classesOn, examMatch, isClassFree } from '../ui/derive.ts';
import { isoLocal } from './context.ts';
import { toolScope, widgetKindsFor } from './contract.ts';

export interface ToolEnv {
  snap: () => Promise<Snapshot>;
  now: () => number;
  /** The worker's RPCs, for mail. */
  call: <M extends keyof Api>(method: M, ...args: Parameters<Api[M]>) => Promise<ReturnType<Api[M]>>;
}

export interface ToolOutcome {
  content: string;
  isError: boolean;
}

/** A tool's input that can't be used: told to the model so it can call again. */
export class BadInput extends Error {}

const ok = (v: unknown): ToolOutcome => ({ content: JSON.stringify(v), isError: false });
const err = (message: string): ToolOutcome => ({ content: message, isError: true });

const str = (v: unknown, name: string, required = true): string => {
  if (typeof v === 'string' && (v.trim() || !required)) return v;
  if (!required && v == null) return '';
  throw new BadInput(`${name} must be a string.`);
};
const strings = (v: unknown, name: string): string[] => {
  if (!Array.isArray(v) || v.some((x) => typeof x !== 'string')) throw new BadInput(`${name} must be a list of strings.`);
  return v as string[];
};
const has = (text: string, part: string) => text.toLowerCase().includes(part.toLowerCase().trim());

/** YYYY-MM-DD, as a real date. */
function day(v: unknown, name: string): Date {
  const s = str(v, name);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(s) || dayKey(fromDayKey(s)) !== s) throw new BadInput(`${name} must be a date as YYYY-MM-DD.`);
  return fromDayKey(s);
}

// ---- Deadlines ----

export type DeadlineStatusWord = 'open' | 'overdue' | 'submitted' | 'watched' | 'marked done';

export function deadlineStatusWord(d: Deadline, att: CourseAttendance[], dismissed: readonly string[], now: number): DeadlineStatusWord {
  if (d.done) return 'submitted';
  if ((vodFor(d, att)?.percent ?? 0) >= 100) return 'watched';
  if (markedDone(d, dismissed)) return 'marked done';
  return d.end < now ? 'overdue' : 'open';
}

/** The deadline a tool id names: its reminderStem. */
export const deadlineById = (snap: Snapshot, id: string): Deadline | undefined => (snap.cache.deadlines?.value ?? []).find((d) => isDue(d) && reminderStem(d) === id);

/** An attendance course by name or part of one. */
export function attendanceFor(snap: Snapshot, name: string): CourseAttendance | undefined {
  const all = snap.cache.attendance?.value ?? [];
  return courseFor(name, all) ?? all.find((c) => has(c.course.name, name));
}

// ---- The read tools ----

const timetableLimit = 60;

type Read = (input: Record<string, unknown>, snap: Snapshot, env: ToolEnv) => Promise<unknown> | unknown;

const reads: Record<string, Read> = {
  get_schedule(input, snap) {
    const from = day(input.from, 'from');
    const to = day(input.to, 'to');
    if (to < from) throw new BadInput('to is before from.');
    const days = Math.round((to.getTime() - from.getTime()) / DAY) + 1;
    if (days > 14) throw new BadInput('At most 14 days at a time.');
    const lessons = snap.cache.lessons;
    if (!lessons) throw new BadInput("The timetable hasn't loaded yet.");
    const classes: unknown[] = [];
    for (let i = 0; i < days; i++) {
      const d = new Date(from.getFullYear(), from.getMonth(), from.getDate() + i);
      if (isClassFree(d)) {
        classes.push({ date: dayKey(d), note: 'exam period, no classes' });
        continue;
      }
      for (const c of classesOn(d, lessons.value)) {
        classes.push({ date: dayKey(d), course: c.lesson.subject, kind: c.lesson.kind || null, room: c.lesson.room || null, teacher: c.lesson.teacher || null, start: isoLocal(c.start), end: isoLocal(c.end) });
      }
    }
    return { as_of: isoLocal(lessons.fetchedAt), classes };
  },

  async search_timetable(input, _, env) {
    const date = day(input.date, 'date');
    const loose = (s: string) => s.toLowerCase().replace(/\s+/g, '');
    const filter = (k: string) => (typeof input[k] === 'string' && (input[k] as string).trim() ? loose(input[k] as string) : null);
    const room = filter('room'), teacher = filter('teacher'), group = filter('group'), course = filter('course');
    let at: number | null = null;
    if (typeof input.at === 'string' && input.at.trim()) {
      const m = /^(\d{1,2}):(\d{2})$/.exec(input.at.trim());
      if (!m) throw new BadInput('at must be a time like 14:30.');
      at = Number(m[1]) * 60 + Number(m[2]);
    }
    if (room == null && teacher == null && group == null && course == null && at == null) {
      throw new BadInput('Give at least one of room, teacher, group, course or at.');
    }
    let campus;
    try {
      campus = await env.call('timetableCampus');
    } catch (e) {
      throw new BadInput(`The EduPage timetable could not be loaded: ${e instanceof Error ? e.message : String(e)}`);
    }
    const minutes = (hhmm: string) => Number(hhmm.split(':')[0]) * 60 + Number(hhmm.split(':')[1]);
    const weekday = date.getDay() === 0 ? 7 : date.getDay();
    const found = campus.lessons
      .filter(({ lesson: l, groups }) =>
        l.weekday === weekday &&
        (room == null || loose(l.room).includes(room)) &&
        (teacher == null || loose(l.teacher).includes(teacher)) &&
        (course == null || loose(l.subject).includes(course)) &&
        (group == null || groups.some((g) => loose(g).includes(group))) &&
        (at == null || (minutes(l.start) <= at && at < minutes(l.end))))
      .sort((a, b) => minutes(a.lesson.start) - minutes(b.lesson.start));
    const at_ = (hhmm: string) => isoLocal(new Date(date.getFullYear(), date.getMonth(), date.getDate(), ...hhmm.split(':').map(Number) as [number, number]).getTime());
    return {
      as_of: isoLocal(campus.fetchedAt),
      date: dayKey(date),
      ...(isClassFree(date) ? { note: 'This day is in an exam period: the regular timetable may not apply.' } : {}),
      classes: found.slice(0, timetableLimit).map(({ lesson: l, groups }) => ({ course: l.subject, groups, room: l.room, teacher: l.teacher, start: at_(l.start), end: at_(l.end) })),
      ...(found.length > timetableLimit ? { truncated: `${found.length - timetableLimit} more; narrow the filters.` } : {}),
    };
  },

  get_deadlines(input, snap, env) {
    const cached = snap.cache.deadlines;
    if (!cached) throw new BadInput("eClass deadlines haven't loaded yet.");
    const now = env.now();
    const all = input.include_done === true;
    const course = input.course == null ? '' : str(input.course, 'course', false);
    const att = snap.cache.attendance?.value ?? [];
    const deadlines = cached.value
      .filter(isDue)
      .filter((d) => !course || has(d.courseName, course))
      .map((d) => ({ d, status: deadlineStatusWord(d, att, snap.settings.dismissed, now) }))
      // Finished more than 2 days ago: submitted then, or due then (overdue, watched, marked done).
      .filter(({ d, status }) => all || status === 'open' || (status === 'submitted' ? (d.doneAt ?? d.end) : d.end) > now - 2 * DAY)
      .sort((a, b) => a.d.end - b.d.end)
      .map(({ d, status }) => ({ id: reminderStem(d), title: rowTitle(d.title), course: d.courseName, kind: d.kind, opens: isoLocal(d.start), due: isoLocal(d.end), status }));
    return { as_of: isoLocal(cached.fetchedAt), deadlines };
  },

  get_attendance(input, snap) {
    const cached = snap.cache.attendance;
    if (!cached) throw new BadInput("eClass attendance hasn't loaded yet.");
    const course = input.course == null ? '' : str(input.course, 'course', false);
    const courses = cached.value
      .filter((c) => !course || has(c.course.name, course))
      .map((c) => {
        const s = AbsenceState.of(c, snap.settings.absenceLimits);
        const status = !c.classes.length ? 'no attendance record' : s.limit == null ? 'limit not set' : s.left! < 0 ? 'over limit' : s.left === 0 ? 'at limit' : s.status === 'warning' ? 'warning' : 'ok';
        return {
          course: c.course.name,
          absences: s.used,
          lates: c.classes.filter((e) => e.mark === 'late').length,
          limit: s.limit,
          left: s.left,
          status,
          vods_watched: c.vods.filter((v) => v.percent >= 100).length,
          vods_total: c.vods.length,
        };
      });
    return { as_of: isoLocal(cached.fetchedAt), courses };
  },

  get_exams(_, snap, env) {
    const match = examMatch(snap, env.now());
    if (!match) return { no_exams: true };
    return {
      period: `${periodName(match.period)}, ${match.period.term}`,
      exams: match.exams.map((e) => ({
        course: e.course.eclass?.name ?? e.course.name,
        date: dayKey(e.exam.start),
        start: isoLocal(e.exam.start),
        end: isoLocal(e.exam.end),
        room: examRoom(e) ?? (e.exam.rooms.length ? `one of ${e.exam.rooms.join(', ')}` : null),
        ...(e.sittings > 1 ? { note: sittingsLine(e) } : {}),
      })),
      ...(match.unlisted.length ? { not_in_exam_timetable: match.unlisted.map((c) => c.name) } : {}),
    };
  },

  get_grades(_, snap) {
    const cached = snap.cache.grades;
    if (!cached) throw new BadInput("INS grades haven't loaded yet.");
    const r = cached.value;
    // Newest term first.
    const byTerm = new Map<number, typeof r.records>();
    for (const g of [...r.records].sort((a, b) => b.termKey - a.termKey)) byTerm.set(g.termKey, [...(byTerm.get(g.termKey) ?? []), g]);
    const terms = [...byTerm.values()].map((records) => ({
      term: records[0].term,
      term_gpa: termGpa(records),
      courses: records.map((g) => ({ course: g.name, credits: g.credits, grade: isGraded(g) ? g.letter : 'not graded yet' })),
    }));
    return { as_of: isoLocal(cached.fetchedAt), gpa: r.gpa, gpa_scale: 4.5, credits: r.creditsEarned, terms };
  },

  get_course_scores(input, snap) {
    const name = str(input.course, 'course');
    const cached = snap.cache.courseGrades;
    if (!cached) throw new BadInput("eClass marks haven't loaded yet.");
    const all = cached.value;
    const g = all.find((x) => x.course.name.toLowerCase() === name.toLowerCase().trim()) ?? all.find((x) => has(x.course.name, name));
    if (!g) throw new BadInput(`No course matches "${name}". Courses: ${all.map((x) => x.course.name).join('; ')}.`);
    const score = CourseScore.of(g);
    const names = [...new Set([...g.categories.map((c) => c.name), ...g.items.map((i) => i.category)])];
    return {
      as_of: isoLocal(cached.fetchedAt),
      course: g.course.name,
      total: score ? Math.round(score.accumulated * 100) / 100 : (g.percent ?? null),
      out_of: score?.outOf ?? 100,
      ...(g.source === 'activities' ? { note: 'The grades page is closed; these come from the assignment and quiz lists, without weights.' } : {}),
      ...(g.source === 'none' ? { note: 'eClass shows no marks for this course.' } : {}),
      categories: names.map((n) => ({
        name: n || 'Course',
        weight: g.categories.find((c) => c.name === n)?.weight ?? null,
        items: g.items.filter((i) => i.category === n).map((i) => ({ title: i.name, score: i.grade ?? (i.mark && i.mark !== '-' ? i.mark : null), max: i.max, weight: i.weight })),
      })),
    };
  },

  async search_mail(input, _, env) {
    const query = input.query == null ? '' : str(input.query, 'query', false);
    const folder = (input.folder == null ? 'inbox' : str(input.folder, 'folder')) as MailFolder;
    if (!['inbox', 'sent', 'drafts', 'deleted', 'junk'].includes(folder)) throw new BadInput('folder must be inbox, sent, drafts, deleted or junk.');
    const limit = Math.min(Math.max(Math.round(typeof input.limit === 'number' ? input.limit : 10), 1), 25);
    const found: MailHeader[] = query.trim() ? await env.call('mailSearch', folder, query.trim(), 0) : await env.call('mailFolder', folder, 0);
    return {
      messages: found.slice(0, limit).map((m) => ({
        id: m.id,
        from: m.from,
        to: m.to,
        subject: m.subject,
        received: isoLocal(m.received),
        unread: m.unread,
        attachments: m.hasAttachments,
        preview: m.preview.slice(0, 200),
      })),
    };
  },

  async read_mail(input, _, env) {
    const m = await env.call('mailMessage', str(input.id, 'id'));
    const line = (l: { name: string; address: string }[]) => l.map((a) => (a.name && a.address ? `${a.name} <${a.address}>` : a.name || a.address)).join(', ');
    const max = 20000;
    return {
      id: m.id,
      from: m.fromAddress && m.from !== m.fromAddress ? `${m.from} <${m.fromAddress}>` : m.from,
      to: line(m.to),
      cc: line(m.cc),
      subject: m.subject,
      received: isoLocal(m.received),
      attachments: m.attachments.map((a) => a.name),
      body: m.body.slice(0, max),
      truncated: m.body.length > max,
    };
  },
};

const notAllowed = 'Not allowed in Ask AI settings.';

/** Whether this call is allowed with these scopes. */
export function allowed(name: string, input: Record<string, unknown>, scopes: AiScope[]): boolean {
  const scope = toolScope(name);
  if (scope === undefined) return false;
  if (scope != null && !scopes.includes(scope)) return false;
  if (name === 'show_widget') return widgetKindsFor(scopes).includes(String(input.kind));
  return true;
}

/** Runs one read tool. Never throws: a failure is a result the model reads. */
export async function runRead(name: string, input: Record<string, unknown>, scopes: AiScope[], env: ToolEnv): Promise<ToolOutcome> {
  if (toolScope(name) === undefined) return err(`There is no tool called ${name}.`);
  if (!allowed(name, input, scopes)) return err(notAllowed);
  try {
    if (name === 'show_widget') {
      checkWidget(input, await env.snap());
      return ok({ shown: true });
    }
    const read = reads[name];
    if (!read) return err(`${name} isn't a read tool.`);
    return ok(await read(input, await env.snap(), env));
  } catch (e) {
    if (e instanceof BadInput) return err(e.message);
    const kind = (e as { name?: string })?.name;
    if (kind === 'LoginRequired') return err('Sign-in needed for this service; the student can sign in in Settings.');
    if (kind === 'NetworkError') return err("Couldn't reach the service. The connection may be down.");
    return err("Couldn't read that.");
  }
}

// ---- Widgets ----

const finite = (v: unknown) => typeof v === 'number' && Number.isFinite(v);

/** Throws BadInput when a widget can't be drawn as asked: unknown ids, missing fields. */
export function checkWidget(input: Record<string, unknown>, snap: Snapshot): void {
  switch (input.kind) {
    case 'deadlines': {
      const ids = strings(input.ids, 'ids');
      if (!ids.length) throw new BadInput('ids is empty.');
      const unknown = ids.filter((id) => !deadlineById(snap, id));
      if (unknown.length) throw new BadInput(`Unknown deadline ids: ${unknown.join(', ')}. Use ids from get_deadlines.`);
      return;
    }
    case 'attendance': {
      const courses = strings(input.courses, 'courses');
      if (!courses.length) throw new BadInput('courses is empty.');
      const unknown = courses.filter((c) => !attendanceFor(snap, c));
      if (unknown.length) throw new BadInput(`No attendance for: ${unknown.join(', ')}.`);
      return;
    }
    case 'schedule':
      day(input.date, 'date');
      return;
    case 'bar_chart': {
      const bars = input.bars;
      if (!Array.isArray(bars) || !bars.length) throw new BadInput('bars is empty.');
      if (bars.some((b) => typeof b?.label !== 'string' || !finite(b?.value) || (b.max != null && !finite(b.max)))) throw new BadInput('Each bar needs a label and a numeric value.');
      return;
    }
    case 'table': {
      const columns = strings(input.columns, 'columns');
      if (!columns.length) throw new BadInput('columns is empty.');
      if (!Array.isArray(input.rows) || input.rows.some((r) => !Array.isArray(r))) throw new BadInput('rows must be a list of lists of strings.');
      return;
    }
    case 'checklist': {
      const items = input.items;
      if (!Array.isArray(items) || !items.length) throw new BadInput('items is empty.');
      if (items.some((i) => typeof i?.text !== 'string')) throw new BadInput('Each item needs text.');
      return;
    }
    default:
      throw new BadInput(`Unknown widget kind: ${String(input.kind)}.`);
  }
}

// ---- Actions ----

export interface DraftProposal {
  to: string[];
  cc: string[];
  subject: string;
  body: string;
  replyToId: string | null;
}

export type ActionProposal = { kind: 'draft_mail'; draft: DraftProposal } | { kind: 'mark_deadline_done'; deadline: Deadline; done: boolean };

/** What an action call proposes, or why it can't be used. */
export function proposeAction(name: string, input: Record<string, unknown>, snap: Snapshot, scopes: AiScope[]): ActionProposal | string {
  try {
    if (name === 'draft_mail') {
      const to = strings(input.to, 'to');
      if (!to.length) throw new BadInput('to is empty.');
      return {
        kind: 'draft_mail',
        draft: {
          to,
          cc: input.cc == null ? [] : strings(input.cc, 'cc'),
          subject: str(input.subject, 'subject', false),
          body: str(input.body, 'body'),
          // Replying needs the original, which only mail may read.
          replyToId: scopes.includes('mail') && typeof input.reply_to_id === 'string' && input.reply_to_id ? input.reply_to_id : null,
        },
      };
    }
    if (name === 'mark_deadline_done') {
      const id = str(input.deadline_id, 'deadline_id');
      if (typeof input.done !== 'boolean') throw new BadInput('done must be true or false.');
      const deadline = deadlineById(snap, id);
      if (!deadline) throw new BadInput(`Unknown deadline id: ${id}. Use an id from get_deadlines.`);
      return { kind: 'mark_deadline_done', deadline, done: input.done };
    }
    return `${name} isn't an action.`;
  } catch (e) {
    return e instanceof BadInput ? e.message : "Couldn't read that.";
  }
}

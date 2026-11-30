// The <app_context> block at the start of each student message (docs/AI.md,
// The Anthropic request): the time, what is allowed, and a short summary of
// only the scopes that are on. Built fresh for every question.

import type { AiScope, Snapshot } from '../core/store.ts';
import { clock, dayDate, dayHeader, dayKey } from '../data/format.ts';
import { AbsenceState, needsAttention } from '../data/status.ts';
import { nextLesson } from '../ui/derive.ts';

/** 2026-12-03T11:00: local time, no offset, as every tool result has it. */
export const isoLocal = (t: number | null | undefined): string | null => (t == null ? null : `${dayKey(t)}T${clock(t)}`);

const zone = () => {
  try {
    return Intl.DateTimeFormat().resolvedOptions().timeZone || 'local time';
  } catch {
    return 'local time';
  }
};

const notLoaded = 'not loaded yet';

export function appContext(snap: Snapshot, scopes: AiScope[], now: number): string {
  const lines = [`Now: ${dayDate(now, new Date(0))}, ${clock(now)} (${zone()})`, `Allowed: ${scopes.length ? scopes.join(', ') : 'nothing'}`];
  const { cache, settings } = snap;

  if (scopes.includes('study')) {
    const lessons = cache.lessons?.value;
    const next = lessons ? nextLesson(lessons, now) : null;
    lines.push(
      `Next class: ${
        !lessons
          ? notLoaded
          : next
            ? `${[next.lesson.subject, next.lesson.kind, next.lesson.room].filter(Boolean).join(', ')}, ${clock(next.start)}–${clock(next.end)} (${dayHeader(next.start, new Date(now)).toLowerCase()})`
            : 'none in the next 7 days'
      }`,
    );
    const deadlines = cache.deadlines?.value;
    const att = cache.attendance?.value ?? [];
    if (!deadlines) {
      lines.push(`Due in the next 3 days: ${notLoaded}`);
    } else {
      const due = needsAttention(deadlines, att, now, settings.dismissed);
      const overdue = due.filter((d) => d.end < now).length;
      lines.push(`Due in the next 3 days: ${due.length - overdue} open, ${overdue} overdue`);
    }
    if (!cache.attendance) {
      lines.push(`Absence limit reached: ${notLoaded}`);
    } else {
      const at = att
        .map((c) => ({ c, s: AbsenceState.of(c, settings.absenceLimits) }))
        .filter(({ s }) => s.status === 'danger')
        .map(({ c, s }) => `${c.course.name} (${s.used} of ${s.limit})`);
      lines.push(`Absence limit reached: ${at.length ? at.join('; ') : 'none'}`);
    }
  }
  if (scopes.includes('grades')) {
    const g = cache.grades?.value;
    lines.push(`GPA: ${g ? `${g.gpa.toFixed(2)} of 4.5` : notLoaded}`);
  }
  if (scopes.includes('mail')) {
    const unread = cache.mailUnread?.value;
    lines.push(`Unread mail: ${unread == null ? notLoaded : unread}`);
  }
  return `<app_context>\n${lines.join('\n')}\n</app_context>`;
}

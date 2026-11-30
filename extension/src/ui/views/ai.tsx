// Ask AI (docs/AI.md): one chat, kept in memory while this page is open. The
// loop (ai/chat.ts) runs here, where its tools read the snapshot and its
// actions wait for the student; each request goes through the worker, which
// holds the key. Answers are rows on paper: the question as a header, the
// answer's text and widgets under it.

import { useEffect, useRef, useState } from 'preact/hooks';
import type { Deadline } from '../../core/models.ts';
import { call } from '../../core/rpc.ts';
import { defaultAiSettings, readSnapshot, type AiSettings, type Snapshot } from '../../core/store.ts';
import { clock, dayDate, dayHeader, fromDayKey, rowTitle } from '../../data/format.ts';
import { courseFor } from '../../data/status.ts';
import { Chat, type Part, type Turn } from '../../ai/chat.ts';
import { allowedScopes, providerMeta } from '../../ai/contract.ts';
import { systemPrompt } from '../../ai/prompt.ts';
import { attendanceFor, deadlineById, type ActionProposal } from '../../ai/tools.ts';
import type { AiError } from '../../services/ai/types.ts';
import { frame, go, Icon, settingsLink, StatusLine } from '../common.tsx';
import { classesOn, isClassFree } from '../derive.ts';
import { Markdown } from '../markdown.tsx';
import { AbsenceRow, DeadlineRow, lessonLine, setMarked } from '../rows.tsx';
import { AiSettingsSection } from './ai_settings.tsx';
import { draftFor, handDraft, type Draft } from './compose.ts';

// ---- The chat, for as long as this page is open ----

let settings: AiSettings = defaultAiSettings;

/** Does what the student confirmed on a card. */
async function act(p: ActionProposal): Promise<unknown> {
  if (p.kind === 'mark_deadline_done') {
    await setMarked(p.deadline, p.done);
    return { done: p.done };
  }
  const { to, cc, subject, body, replyToId } = p.draft;
  let draft: Draft = { kind: 'fresh', to: to.join(', '), cc: cc.join(', '), bcc: '', subject, body, unsaved: true };
  if (replyToId) {
    // A reply goes to whoever Exchange says; the original comes from the server.
    const original = await call('mailMessage', replyToId).catch(() => null);
    if (original) draft = { ...draftFor('reply', original), body, unsaved: true };
  }
  handDraft(draft);
  go('compose');
  return { opened_in_compose: true };
}

export const chat = new Chat({
  provider: () => settings.provider,
  scopes: () => allowedScopes(settings),
  system: systemPrompt,
  send: (provider, request) => call('aiSend', provider, request),
  env: { snap: readSnapshot, now: () => Date.now(), call },
  act,
});

function useChat(): Chat {
  const [, setTick] = useState(0);
  useEffect(() => chat.subscribe(() => setTick((n) => n + 1)), []);
  return chat;
}

// ---- Widgets ----

type Input = Record<string, unknown>;
const list = <T,>(v: unknown): T[] => (Array.isArray(v) ? (v as T[]) : []);
const text = (v: unknown) => (typeof v === 'string' ? v : v == null ? '' : String(v));

function Figure({ title, children }: { title?: unknown; children: preact.ComponentChildren }) {
  return (
    <figure class="ai-widget">
      {typeof title === 'string' && title && <figcaption class="t-ll">{title}</figcaption>}
      {children}
    </figure>
  );
}

function BarChart({ input }: { input: Input }) {
  const bars = list<{ label: string; value: number; max?: number }>(input.bars);
  const top = Math.max(...bars.map((b) => b.value), 0) || 1;
  const unit = text(input.unit);
  return (
    <Figure title={input.title}>
      <div class="ai-bars">
        {bars.map((b, i) => {
          const of = b.max ?? top;
          const share = of > 0 ? Math.min(Math.max(b.value / of, 0), 1) : 0;
          return (
            <div class="ai-bar" key={i}>
              <span class="t-bm label">{b.label}</span>
              <span class="track"><i style={{ width: `${share * 100}%` }} /></span>
              <span class="t-num tnum value">
                {b.value}
                {b.max != null ? ` / ${b.max}` : ''}
                {unit ? ` ${unit}` : ''}
              </span>
            </div>
          );
        })}
      </div>
    </Figure>
  );
}

function Table({ input }: { input: Input }) {
  const columns = list<string>(input.columns).map(text);
  const rows = list<unknown[]>(input.rows);
  return (
    <Figure title={input.title}>
      <div class="ai-table-wrap">
        <table class="ai-table">
          <thead>
            <tr>{columns.map((c, i) => <th key={i}>{c}</th>)}</tr>
          </thead>
          <tbody>
            {rows.map((r, i) => (
              <tr key={i}>{columns.map((_, j) => <td key={j}>{text(list(r)[j])}</td>)}</tr>
            ))}
          </tbody>
        </table>
      </div>
    </Figure>
  );
}

function Checklist({ input }: { input: Input }) {
  const items = list<{ text: string; done?: boolean }>(input.items);
  return (
    <Figure title={input.title}>
      <ul class="ai-check">
        {items.map((it, i) => (
          <li key={i} class={it.done ? 'done' : ''}>
            <span class="box"><Icon name={it.done ? 'ok' : 'box'} title={it.done ? 'Done' : 'Not done'} /></span>
            <span class="t-bl">{text(it.text)}</span>
          </li>
        ))}
      </ul>
    </Figure>
  );
}

function ScheduleDay({ input, snap }: { input: Input; snap: Snapshot }) {
  const day = fromDayKey(text(input.date));
  const lessons = snap.cache.lessons?.value ?? [];
  const att = snap.cache.attendance?.value ?? [];
  const classes = classesOn(day, lessons);
  return (
    <Figure title={typeof input.title === 'string' && input.title ? input.title : dayHeader(day)}>
      {classes.length ? (
        <div class="rows">
          {classes.map((c) => {
            const course = courseFor(c.lesson.subject, att);
            return (
              <a key={c.start} class="row" href={course ? `#/courses/${course.course.id}` : `#/schedule/${text(input.date)}`}>
                <div class="t-num tnum row-time">
                  <span>{clock(c.start)}</span>
                  <span class="t-num-s muted">{clock(c.end)}</span>
                </div>
                <div class="main">
                  <span class="t-tm">{c.lesson.subject}</span>
                  <span class="t-bm muted">{[lessonLine(c.lesson), c.lesson.teacher].filter(Boolean).join(' · ')}</span>
                </div>
              </a>
            );
          })}
        </div>
      ) : (
        <p class="empty">{isClassFree(day) ? `No classes on ${dayDate(day)}: exam period.` : `No classes on ${dayDate(day)}.`}</p>
      )}
    </Figure>
  );
}

function Widget({ input, snap, now }: { input: Input; snap: Snapshot; now: number }) {
  switch (input.kind) {
    case 'deadlines': {
      const att = snap.cache.attendance?.value ?? [];
      const found = list<string>(input.ids).map((id) => deadlineById(snap, id)).filter((d): d is Deadline => !!d);
      return (
        <Figure title={input.title}>
          <div class="rows">{found.map((d) => <DeadlineRow key={`${d.moduleId}${d.title}${d.end}`} d={d} att={att} now={now} dismissed={snap.settings.dismissed} showDay />)}</div>
        </Figure>
      );
    }
    case 'attendance': {
      const lessons = snap.cache.lessons?.value ?? [];
      const found = [...new Set(list<string>(input.courses).map((c) => attendanceFor(snap, c)).filter((c) => !!c))];
      return (
        <Figure title={input.title}>
          <div class="rows">{found.map((c) => <AbsenceRow key={c!.course.id} c={c!} limits={snap.settings.absenceLimits} lessons={lessons} now={now} href={`#/courses/${c!.course.id}`} />)}</div>
        </Figure>
      );
    }
    case 'schedule':
      return <ScheduleDay input={input} snap={snap} />;
    case 'bar_chart':
      return <BarChart input={input} />;
    case 'table':
      return <Table input={input} />;
    case 'checklist':
      return <Checklist input={input} />;
    default:
      return null;
  }
}

// ---- Action cards ----

function ActionCard({ part }: { part: Extract<Part, { kind: 'action' }> }) {
  const p = part.proposal;
  const answer = (yes: boolean) => chat.answer(part.key, yes);
  const pending = part.state === 'pending';
  let body: preact.ComponentChildren;
  let confirm: string;
  let doneWords: string;
  if (p.kind === 'draft_mail') {
    const d = p.draft;
    confirm = 'Open in Mail';
    doneWords = 'Opened in Mail.';
    body = (
      <>
        <span class="t-ll">{d.replyToId ? 'Reply' : 'New message'}</span>
        <dl class="ai-mail">
          {!d.replyToId && (
            <>
              <dt class="t-bm muted">To</dt>
              <dd>{d.to.join(', ')}</dd>
            </>
          )}
          {!d.replyToId && d.cc.length > 0 && (
            <>
              <dt class="t-bm muted">Cc</dt>
              <dd>{d.cc.join(', ')}</dd>
            </>
          )}
          {!d.replyToId && (
            <>
              <dt class="t-bm muted">Subject</dt>
              <dd>{d.subject || '(no subject)'}</dd>
            </>
          )}
        </dl>
        <p class="ai-mail-body t-bl">{d.body}</p>
        <span class="t-bm muted">It opens in Mail for you to check and send. Nothing is sent from here.</span>
      </>
    );
  } else {
    confirm = p.done ? 'Mark as done' : 'Mark not done';
    doneWords = p.done ? 'Marked done.' : 'Marked not done.';
    body = (
      <>
        <span class="t-ll">
          {p.done ? 'Mark' : 'Unmark'} {rowTitle(p.deadline.title)} {p.done ? 'done' : 'as done'}?
        </span>
        <span class="t-bm muted">{p.deadline.courseName}</span>
      </>
    );
  }
  return (
    <div class="ai-action" role="group" aria-label="Proposed action">
      {body}
      {pending ? (
        <div class="ai-action-buttons">
          <button class="btn" onClick={() => answer(false)}>Cancel</button>
          <button class="btn filled" onClick={() => answer(true)}>{confirm}</button>
        </div>
      ) : part.state === 'confirmed' ? (
        <StatusLine status="ok">{doneWords}</StatusLine>
      ) : part.state === 'failed' ? (
        <StatusLine status="danger">Couldn't do that.</StatusLine>
      ) : (
        <span class="t-bm muted">Cancelled.</span>
      )}
    </div>
  );
}

// ---- Turns ----

function errorWords(e: AiError, label: string): string {
  switch (e.kind) {
    case 'auth':
      return `${label} refused the API key.`;
    case 'rateLimit':
      return `${label} is busy, or the key has reached its limit. Try again in a minute.`;
    case 'server':
      return `${label} couldn't answer just now.`;
    case 'network':
      return `Couldn't reach ${label}. Check the connection.`;
    default:
      return `${label} couldn't take this question.`;
  }
}

function TurnView({ turn, last, snap, now, provider }: { turn: Turn; last: boolean; snap: Snapshot; now: number; provider: string }) {
  const label = providerMeta(provider).label;
  return (
    <article class="ai-turn">
      <h2 class="ai-q">{turn.question}</h2>
      {turn.parts.map((p, i) =>
        p.kind === 'text' ? <Markdown key={i} text={p.text} /> : p.kind === 'widget' ? <Widget key={i} input={p.input} snap={snap} now={now} /> : <ActionCard key={p.key} part={p} />,
      )}
      {turn.step && (
        <p class="ai-step t-bm muted" aria-live="polite">
          {turn.step}
        </p>
      )}
      {turn.note && <StatusLine status="info">{turn.note}</StatusLine>}
      {turn.error && (
        <div class="error-row" role="alert" title={turn.error.message}>
          <StatusLine status="danger">{errorWords(turn.error, label)}</StatusLine>
          <span class="grow" />
          {turn.error.kind === 'auth' ? <a class="btn" {...settingsLink('/ai')}>Ask AI settings</a> : last && <button class="btn" onClick={() => void chat.retry()}>Retry</button>}
        </div>
      )}
      {turn.done && (
        <div class="ai-foot">
          <span class="t-bs muted">{turn.label}</span>
          {last && chat.canThinkHarder && (
            <button class="btn quiet" onClick={() => void chat.thinkHarder()}>Think harder</button>
          )}
        </div>
      )}
    </article>
  );
}

const starters = {
  study: ['Where is my next class?', "What's due this week?", 'Am I close to any absence limit?'],
  grades: ['What is my score in each course so far?'],
  mail: ['Any new mail from my professors?'],
};

function Empty({ ai }: { ai: AiSettings }) {
  const scopes = allowedScopes(ai);
  const asks = [...(scopes.includes('study') ? starters.study : []), ...(scopes.includes('grades') ? starters.grades : []), ...(scopes.includes('mail') ? starters.mail : [])];
  return (
    <div class="ai-empty">
      <p class="t-bl" style={{ margin: 0 }}>Ask about your classes, deadlines, attendance, grades or mail: whatever you allowed in Ask AI settings.</p>
      {asks.length > 0 && (
        <div class="chips">
          {asks.map((q) => (
            <button key={q} class="chip" onClick={() => void chat.ask(q, ai.model)}>{q}</button>
          ))}
        </div>
      )}
    </div>
  );
}

export function Ai({ snap, now }: { snap: Snapshot; now: number }) {
  const { ai } = snap.settings;
  settings = ai;
  useChat();
  const [draft, setDraft] = useState('');
  const log = useRef<HTMLDivElement>(null);
  // Leaving the screen with a card open counts as Cancel.
  useEffect(() => () => chat.declinePending(), []);
  const parts = chat.turns.reduce((n, t) => n + t.parts.length + (t.done ? 1 : 0) + (t.error ? 1 : 0), 0);
  useEffect(() => {
    const el = log.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [chat.turns.length, parts, chat.turns[chat.turns.length - 1]?.step]);

  if (!ai.acknowledged || !snap.aiKeys.includes(ai.provider)) {
    return (
      <div class="ai-setup">
        {frame === 'popup' ? (
          <>
            <p class="t-bl">Ask AI answers questions about your timetable, deadlines, attendance, grades and mail, using your own {providerMeta(ai.provider).label} API key. It is experimental.</p>
            <a class="btn filled" {...settingsLink('/ai')}>Set up Ask AI</a>
          </>
        ) : (
          <AiSettingsSection snap={snap} />
        )}
      </div>
    );
  }

  const send = (e?: Event) => {
    e?.preventDefault();
    const q = draft.trim();
    if (!q || chat.busy) return;
    setDraft('');
    void chat.ask(q, ai.model);
  };

  return (
    <div class="ai">
      <div class="ai-tools">
        <span class="t-bs muted">Experimental · answers can be wrong</span>
        <span class="grow" />
        <button class="btn" disabled={!chat.turns.length} onClick={() => chat.reset()}>New chat</button>
        <a class="btn" {...settingsLink('/ai')}>Settings</a>
      </div>
      <div class="ai-log" ref={log}>
        {chat.turns.length === 0 ? <Empty ai={ai} /> : chat.turns.map((t, i) => <TurnView key={t.id} turn={t} last={i === chat.turns.length - 1} snap={snap} now={now} provider={ai.provider} />)}
      </div>
      <form class="ai-composer" onSubmit={send}>
        <textarea
          class="input"
          rows={2}
          aria-label="Ask a question"
          placeholder="Ask about your classes, deadlines, grades or mail"
          value={draft}
          onInput={(e) => setDraft((e.target as HTMLTextAreaElement).value)}
          onKeyDown={(e) => {
            if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) send(e);
          }}
        />
        <button class="btn outline" disabled={!draft.trim() || chat.busy} aria-label="Send" title="Send">
          <Icon name="send" />
        </button>
      </form>
    </div>
  );
}

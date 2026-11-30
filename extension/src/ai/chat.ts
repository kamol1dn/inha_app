// One Ask AI chat and its loop (docs/AI.md, The loop). Provider-neutral: the
// request goes out through `send` (the worker, in the extension), tools run
// here, and actions wait for the student. Kept in memory only.

import type { AiScope } from '../core/store.ts';
import type { AiBlock, AiError, AiMessage, AiRequest, AiSendResult, AiToolCall, AiToolResult } from '../services/ai/types.ts';
import { higher, isAction, route, tierSpec, tiers, toolsFor, type Tier } from './contract.ts';
import { allowed, proposeAction, runRead, type ActionProposal, type ToolEnv, type ToolOutcome } from './tools.ts';
import { appContext } from './context.ts';

export type Part =
  | { kind: 'text'; text: string }
  | { kind: 'widget'; input: Record<string, unknown> }
  | { kind: 'action'; key: string; proposal: ActionProposal; state: 'pending' | 'confirmed' | 'declined' | 'failed' };

export interface Turn {
  id: number;
  question: string;
  tier: Tier;
  /** The model's label: the tier's, or the model that stepped in for it. */
  label: string;
  parts: Part[];
  /** What it is doing now, while it works. */
  step: string | null;
  /** How it ended, when not plainly: cut off, declined, too many steps. */
  note: string | null;
  error: AiError | null;
  done: boolean;
  /** Where its messages start in the history. */
  start: number;
  requests: number;
}

export interface ChatDeps {
  provider: () => string;
  scopes: () => AiScope[];
  system: string;
  send: (provider: string, request: AiRequest) => Promise<AiSendResult>;
  env: ToolEnv;
  /** Carries out an action the student confirmed; what it returns goes back to the model. */
  act: (p: ActionProposal) => Promise<unknown>;
}

export const maxRequests = 8;
export const thinkHarderText = 'Think harder about that.';

const stepWords: Record<string, string> = {
  get_schedule: 'Reading the timetable…',
  get_deadlines: 'Reading deadlines…',
  get_attendance: 'Reading attendance…',
  get_exams: 'Reading exams…',
  search_timetable: 'Searching the university timetable…',
  get_grades: 'Reading grades…',
  get_course_scores: 'Reading scores…',
  search_mail: 'Searching mail…',
  read_mail: 'Reading a message…',
};
const thinking = 'Thinking…';

const result = (callId: string, o: ToolOutcome): AiToolResult => ({ type: 'toolResult', callId, content: o.content, isError: o.isError });

/** The label for what answered: the tier's own, or the tier whose model stepped in, or the model's id. */
function labelFor(provider: string, tier: Tier, model: string): string {
  const spec = tierSpec(provider, tier);
  if (!model || model === spec.model) return spec.label;
  return tiers.map((t) => tierSpec(provider, t)).find((s) => s.model === model)?.label ?? model;
}

export class Chat {
  turns: Turn[] = [];
  messages: AiMessage[] = [];
  private deps: ChatDeps;
  private listeners = new Set<() => void>();
  private pending = new Map<string, (yes: boolean) => void>();
  private generation = 0;
  private nextId = 1;

  constructor(deps: ChatDeps) {
    this.deps = deps;
  }

  subscribe(fn: () => void): () => void {
    this.listeners.add(fn);
    return () => this.listeners.delete(fn);
  }

  private emit() {
    for (const fn of this.listeners) fn();
  }

  get busy(): boolean {
    const last = this.turns[this.turns.length - 1];
    return !!last && !last.done && !last.error;
  }

  /** The last answer can be asked again one tier up. */
  get canThinkHarder(): boolean {
    const last = this.turns[this.turns.length - 1];
    return !!last && last.done && !last.error && higher(last.tier) != null;
  }

  /** Asks a question: routed when `choice` is auto, else on that tier. */
  async ask(question: string, choice: Tier | 'auto'): Promise<void> {
    const q = question.trim();
    if (!q || this.busy) return;
    // A question that failed and wasn't retried leaves the history as it was before it.
    const last = this.turns[this.turns.length - 1];
    if (last?.error) {
      this.messages.length = last.start;
      this.turns.pop();
    }
    const prior = this.turns.length;
    const tier = choice === 'auto' ? route(q, prior) : choice;
    const turn: Turn = { id: this.nextId++, question: q, tier, label: tierSpec(this.deps.provider(), tier).label, parts: [], step: thinking, note: null, error: null, done: false, start: this.messages.length, requests: 0 };
    this.turns.push(turn);
    const scopes = this.deps.scopes();
    const snap = await this.deps.env.snap();
    this.messages.push({ role: 'user', blocks: [...this.unanswered(), { type: 'text', text: appContext(snap, scopes, this.deps.env.now()) }, { type: 'text', text: q }] });
    await this.run(turn);
  }

  /** The same question again, one tier up, with the answer still in the history. */
  thinkHarder(): Promise<void> {
    const last = this.turns[this.turns.length - 1];
    const up = last && higher(last.tier);
    if (!up || !this.canThinkHarder) return Promise.resolve();
    return this.ask(thinkHarderText, up);
  }

  /** Sends the failed request again. */
  async retry(): Promise<void> {
    const last = this.turns[this.turns.length - 1];
    if (!last?.error) return;
    last.error = null;
    last.step = thinking;
    await this.run(last);
  }

  /** The student's answer to an action card. */
  answer(key: string, yes: boolean): void {
    const resolve = this.pending.get(key);
    this.pending.delete(key);
    resolve?.(yes);
  }

  /** Leaving the screen with a card open counts as Cancel. */
  declinePending(): void {
    for (const key of [...this.pending.keys()]) this.answer(key, false);
  }

  /** A new chat: nothing of this one is kept. */
  reset(): void {
    this.generation++;
    this.declinePending();
    this.turns = [];
    this.messages = [];
    this.emit();
  }

  /** Tool calls the last assistant message left without results (an answer cut off), answered as not run, so the history stays valid. */
  private unanswered(): AiBlock[] {
    const last = this.messages[this.messages.length - 1];
    if (last?.role !== 'assistant') return [];
    return last.blocks.filter((b): b is AiToolCall => b.type === 'toolCall').map((c) => ({ type: 'toolResult', callId: c.id, content: 'Not run.', isError: true }));
  }

  private async run(turn: Turn): Promise<void> {
    const gen = this.generation;
    const live = () => gen === this.generation;
    const provider = this.deps.provider();
    const scopes = this.deps.scopes();
    this.emit();
    while (live()) {
      if (turn.requests >= maxRequests) {
        turn.note = 'Stopped after too many steps.';
        break;
      }
      const spec = tierSpec(provider, turn.tier);
      let res: AiSendResult;
      try {
        res = await this.deps.send(provider, { tier: { model: spec.model, options: spec.options }, system: this.deps.system, tools: toolsFor(scopes), messages: this.messages });
      } catch (e) {
        res = { error: { kind: 'network', message: (e as Error)?.message ?? String(e) } };
      }
      if (!live()) return;
      turn.requests++;
      if ('error' in res) {
        turn.error = res.error;
        turn.step = null;
        this.emit();
        return;
      }
      const reply = res.reply;
      this.messages.push({ role: 'assistant', blocks: reply.blocks });
      turn.label = labelFor(provider, turn.tier, reply.model);
      const calls = reply.blocks.filter((b): b is AiToolCall => b.type === 'toolCall');

      if (reply.stop === 'toolCalls' && calls.length) {
        const results = await this.runCalls(turn, reply.blocks, scopes, live);
        if (!live()) return;
        this.messages.push({ role: 'user', blocks: results });
        turn.step = thinking;
        this.emit();
        continue;
      }
      for (const b of reply.blocks) if (b.type === 'text' && b.text.trim()) turn.parts.push({ kind: 'text', text: b.text });
      if (reply.stop === 'maxTokens') turn.note = 'The answer was cut off.';
      if (reply.stop === 'refused') turn.note = 'The model declined to answer this one.';
      break;
    }
    if (!live()) return;
    turn.step = null;
    turn.done = true;
    this.emit();
  }

  /**
   * Every call of one assistant message: text and widgets drawn in order, the
   * reads together, then each action on its own card, in order. All results
   * go back in one message, in the calls' order.
   */
  private async runCalls(turn: Turn, blocks: AiBlock[], scopes: AiScope[], live: () => boolean): Promise<AiToolResult[]> {
    const { env } = this.deps;
    const outcomes = new Map<string, Promise<ToolOutcome> | ToolOutcome>();
    const actions: AiToolCall[] = [];
    const firstRead = blocks.find((b): b is AiToolCall => b.type === 'toolCall' && b.name in stepWords);
    turn.step = firstRead ? stepWords[firstRead.name] : thinking;
    this.emit();
    for (const b of blocks) {
      if (b.type === 'text') {
        if (b.text.trim()) turn.parts.push({ kind: 'text', text: b.text });
      } else if (b.type === 'toolCall') {
        if (b.name === 'show_widget') {
          const o = await runRead(b.name, b.input, scopes, env);
          if (!o.isError) turn.parts.push({ kind: 'widget', input: b.input });
          outcomes.set(b.id, o);
        } else if (isAction(b.name)) {
          actions.push(b);
        } else {
          outcomes.set(b.id, runRead(b.name, b.input, scopes, env));
        }
      }
    }
    this.emit();
    for (const [id, o] of outcomes) outcomes.set(id, await o);
    for (const c of actions) {
      if (!live()) break;
      outcomes.set(c.id, await this.runAction(turn, c, scopes));
    }
    return blocks
      .filter((b): b is AiToolCall => b.type === 'toolCall')
      .map((c) => result(c.id, (outcomes.get(c.id) as ToolOutcome | undefined) ?? { content: 'Not run.', isError: true }));
  }

  private async runAction(turn: Turn, c: AiToolCall, scopes: AiScope[]): Promise<ToolOutcome> {
    if (!allowed(c.name, c.input, scopes)) return { content: 'Not allowed in Ask AI settings.', isError: true };
    const proposal = proposeAction(c.name, c.input, await this.deps.env.snap(), scopes);
    if (typeof proposal === 'string') return { content: proposal, isError: true };
    const part: Extract<Part, { kind: 'action' }> = { kind: 'action', key: `${turn.id}:${c.id}`, proposal, state: 'pending' };
    turn.parts.push(part);
    turn.step = null;
    this.emit();
    const yes = await new Promise<boolean>((resolve) => this.pending.set(part.key, resolve));
    if (!yes) {
      part.state = 'declined';
      this.emit();
      return { content: JSON.stringify({ declined: true }), isError: false };
    }
    try {
      const r = await this.deps.act(proposal);
      part.state = 'confirmed';
      this.emit();
      return { content: JSON.stringify(r), isError: false };
    } catch {
      part.state = 'failed';
      this.emit();
      return { content: "Couldn't do that.", isError: true };
    }
  }
}

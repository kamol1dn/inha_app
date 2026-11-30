// The shared contract (docs/AI.md): the tools and widget kinds from
// assets/ai/tools.json, and the routing from assets/ai/routing.json, read the
// same way the app reads them. Behaviour changes there, not here.

import toolsFile from '../../../assets/ai/tools.json' with { type: 'json' };
import routing from '../../../assets/ai/routing.json' with { type: 'json' };
import { aiScopes, type AiScope, type AiSettings, type AiTierChoice } from '../core/store.ts';
import type { AiTool } from '../services/ai/types.ts';

export type Tier = Exclude<AiTierChoice, 'auto'>;
export const tiers: Tier[] = ['fast', 'balanced', 'deep'];

interface ToolEntry {
  name: string;
  scope: AiScope | null;
  description: string;
  input_schema: Record<string, unknown>;
}

const entries = toolsFile.tools as ToolEntry[];
const widgetKinds = toolsFile.widgetKinds as Record<string, AiScope | null>;

/** The scopes on now: every one in Auto, the ticked ones in Custom, always in the same order. */
export const allowedScopes = (ai: AiSettings): AiScope[] => (ai.mode === 'auto' ? [...aiScopes] : aiScopes.filter((s) => ai.scopes.includes(s)));

/** A tool's scope: null for one always allowed, undefined for no such tool. */
export const toolScope = (name: string): AiScope | null | undefined => entries.find((t) => t.name === name)?.scope;

export const isAction = (name: string) => toolScope(name) === 'actions';

/** The widget kinds the scopes allow, in tools.json's order. */
export const widgetKindsFor = (scopes: AiScope[]): string[] => Object.keys(widgetKinds).filter((k) => widgetKinds[k] == null || scopes.includes(widgetKinds[k]!));

/** The tools sent for these scopes: always the same list, in the file's order, for the same scopes, so the prefix caches. */
export function toolsFor(scopes: AiScope[]): AiTool[] {
  return entries
    .filter((t) => t.scope == null || scopes.includes(t.scope))
    .map((t) => {
      let schema = t.input_schema;
      if (t.name === 'show_widget') {
        const props = schema.properties as Record<string, Record<string, unknown>>;
        schema = { ...schema, properties: { ...props, kind: { ...props.kind, enum: widgetKindsFor(scopes) } } };
      }
      return { name: t.name, description: t.description, schema };
    });
}

// ---- Providers and tiers ----

export interface TierSpec {
  model: string;
  label: string;
  options: Record<string, unknown>;
}

export interface ProviderMeta {
  label: string;
  keyPrefix: string;
  keyUrl: string;
  tiers: Record<Tier, TierSpec>;
}

const providerList = routing.providers as Record<string, ProviderMeta>;

export const providerMeta = (id: string): ProviderMeta => providerList[id] ?? providerList.anthropic;

export const tierSpec = (provider: string, tier: Tier): TierSpec => providerMeta(provider).tiers[tier];

/** One tier up, for Think harder; null from the top. */
export const higher = (t: Tier): Tier | null => tiers[tiers.indexOf(t) + 1] ?? null;

// ---- Routing (docs/AI.md, Routing) ----

/** How hard a question looks: `prior` is how many the student already asked in this chat. */
export function route(question: string, prior: number): Tier {
  const q = question.toLowerCase().trim();
  let score = 0;
  if (q.length > 160) score++;
  if (q.length > 400) score++;
  score += 2 * Math.min(routing.deep.filter((w) => q.includes(w)).length, 2);
  if (routing.write.some((w) => q.includes(w))) score++;
  if (routing.topics.filter((group) => group.some((w) => q.includes(w))).length >= 2) score++;
  if (prior >= 6) score++;
  return score === 0 ? 'fast' : score <= 2 ? 'balanced' : 'deep';
}

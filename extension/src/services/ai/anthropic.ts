// The Anthropic provider: the only module that imports the SDK (docs/AI.md,
// The Anthropic request). It runs in the worker, which holds the key.

import Anthropic from '@anthropic-ai/sdk';
import type { BetaContentBlock, BetaContentBlockParam, BetaMessageParam, BetaToolUnion } from '@anthropic-ai/sdk/resources/beta/messages/messages';
import routing from '../../../../assets/ai/routing.json' with { type: 'json' };
import { AiFailure, type AiBlock, type AiMessage, type AiProvider, type AiReply, type AiRequest, type AiStop } from './types.ts';

const ID = 'anthropic';
const meta = routing.providers.anthropic;

/** The tier's options in routing.json. */
interface Options {
  effort?: 'low' | 'medium' | 'high' | 'xhigh' | 'max';
  fallbacks?: boolean;
}

/** A neutral block as Anthropic takes it back. Another provider's opaque blocks are dropped. */
function toParam(b: AiBlock): BetaContentBlockParam | null {
  switch (b.type) {
    case 'text':
      return b.provider === ID && b.raw ? (b.raw as BetaContentBlockParam) : { type: 'text', text: b.text };
    case 'toolCall':
      return b.provider === ID && b.raw ? (b.raw as BetaContentBlockParam) : { type: 'tool_use', id: b.id, name: b.name, input: b.input };
    case 'toolResult':
      return { type: 'tool_result', tool_use_id: b.callId, content: b.content, ...(b.isError ? { is_error: true } : {}) };
    case 'opaque':
      return b.provider === ID ? (b.raw as BetaContentBlockParam) : null;
  }
}

export function toMessages(messages: AiMessage[]): BetaMessageParam[] {
  return messages
    .map((m) => ({ role: m.role, content: m.blocks.map(toParam).filter((b): b is BetaContentBlockParam => b != null) }))
    .filter((m) => m.content.length > 0);
}

/** Anthropic's reply as neutral blocks. Every block keeps its original, so the history goes back byte for byte. */
export function fromContent(content: BetaContentBlock[]): AiBlock[] {
  return content.map((b): AiBlock => {
    if (b.type === 'text') return { type: 'text', text: b.text, provider: ID, raw: b };
    if (b.type === 'tool_use') return { type: 'toolCall', id: b.id, name: b.name, input: (b.input ?? {}) as Record<string, unknown>, provider: ID, raw: b };
    return { type: 'opaque', provider: ID, raw: b };
  });
}

export function stopOf(reason: string | null | undefined): AiStop {
  switch (reason) {
    case 'tool_use':
      return 'toolCalls';
    case 'max_tokens':
    case 'model_context_window_exceeded':
      return 'maxTokens';
    case 'refusal':
      return 'refused';
    default:
      return 'end';
  }
}

/** The request body, apart from the key. Exported for the tests. */
export function body(req: AiRequest) {
  const options = req.tier.options as Options;
  return {
    model: req.tier.model,
    max_tokens: 16000,
    system: req.system,
    tools: req.tools.map((t) => ({ name: t.name, description: t.description, input_schema: t.schema }) as BetaToolUnion),
    ...(options.effort ? { output_config: { effort: options.effort } } : {}),
    // The system prompt and tools stay the same for a set of scopes, so the prefix caches.
    cache_control: { type: 'ephemeral' as const },
    // On a policy decline the API runs the request again on a model it picks, inside the same call.
    ...(options.fallbacks ? { fallbacks: 'default' as const, betas: ['server-side-fallback-2026-07-01'] } : {}),
    messages: toMessages(req.messages),
  };
}

/** The API's own sentence, without the status and JSON around it. */
function said(e: InstanceType<typeof Anthropic.APIError>): string {
  const inner = (e.error as { error?: { message?: string } } | undefined)?.error?.message;
  return inner || e.message;
}

function failure(e: unknown): AiFailure {
  if (e instanceof Anthropic.APIConnectionError) return new AiFailure('network', e.message);
  if (e instanceof Anthropic.AuthenticationError || e instanceof Anthropic.PermissionDeniedError) return new AiFailure('auth', said(e));
  if (e instanceof Anthropic.RateLimitError) return new AiFailure('rateLimit', said(e));
  if (e instanceof Anthropic.APIError) return new AiFailure((e.status ?? 0) >= 500 ? 'server' : 'badRequest', said(e));
  return new AiFailure('network', (e as Error)?.message ?? String(e));
}

export const anthropic: AiProvider = {
  id: ID,
  label: meta.label,
  keyPrefix: meta.keyPrefix,
  keyUrl: meta.keyUrl,
  async send(req: AiRequest, apiKey: string): Promise<AiReply> {
    // The worker is not a web page, but the SDK can't tell, so it needs telling that the key is meant to be here.
    const client = new Anthropic({ apiKey, dangerouslyAllowBrowser: true, maxRetries: 1, timeout: 4 * 60e3 });
    try {
      const m = await client.beta.messages.create(body(req));
      return { blocks: fromContent(m.content), stop: stopOf(m.stop_reason), model: m.model };
    } catch (e) {
      throw failure(e);
    }
  },
};

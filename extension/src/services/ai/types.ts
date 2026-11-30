// Ask AI's provider-neutral shapes (docs/AI.md, Providers). The loop, the
// tools, routing, the context and the widgets speak only these; a provider
// module (anthropic.ts) is the one place that knows a vendor's wire format.
// The same names as the app's Dart side.

/** Text the model wrote, or the student's own. */
export interface AiText {
  type: 'text';
  text: string;
  /** The provider's own block, when it came from one: sent back as it was, so nothing in the history changes. */
  provider?: string;
  raw?: unknown;
}

/** The model asks for a tool. */
export interface AiToolCall {
  type: 'toolCall';
  id: string;
  name: string;
  input: Record<string, unknown>;
  provider?: string;
  raw?: unknown;
}

/** What a tool answered, in the next user message. */
export interface AiToolResult {
  type: 'toolResult';
  callId: string;
  content: string;
  isError: boolean;
}

/** Anything else a provider returned (Anthropic's thinking and fallback blocks): back to that provider unchanged, dropped for any other, never shown. */
export interface AiOpaque {
  type: 'opaque';
  provider: string;
  raw: unknown;
}

export type AiBlock = AiText | AiToolCall | AiToolResult | AiOpaque;

export interface AiMessage {
  role: 'user' | 'assistant';
  blocks: AiBlock[];
}

/** A tools.json entry without its scope. */
export interface AiTool {
  name: string;
  description: string;
  schema: Record<string, unknown>;
}

export interface AiRequest {
  /** The tier's model, and its options from routing.json, which only the provider reads. */
  tier: { model: string; options: Record<string, unknown> };
  system: string;
  tools: AiTool[];
  messages: AiMessage[];
}

export type AiStop = 'end' | 'toolCalls' | 'maxTokens' | 'refused';

export interface AiReply {
  blocks: AiBlock[];
  stop: AiStop;
  /** The model that answered: a fallback may have stepped in. */
  model: string;
}

export type AiErrorKind = 'auth' | 'rateLimit' | 'server' | 'network' | 'badRequest';

export interface AiError {
  kind: AiErrorKind;
  message: string;
}

/** Thrown by a provider's send, so the kind survives. */
export class AiFailure extends Error {
  readonly kind: AiErrorKind;
  constructor(kind: AiErrorKind, message: string) {
    super(message);
    this.name = 'AiFailure';
    this.kind = kind;
  }
}

export interface AiProvider {
  id: string;
  label: string;
  keyPrefix: string;
  keyUrl: string;
  /** One request. Throws AiFailure. */
  send(req: AiRequest, apiKey: string): Promise<AiReply>;
}

/** What the worker answers a page's aiSend with: errors as values, so their kind crosses the message boundary. */
export type AiSendResult = { reply: AiReply } | { error: AiError };

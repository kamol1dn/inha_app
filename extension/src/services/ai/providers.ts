// Every provider, by id. Only the worker imports this: it pulls in the SDKs.
// A new provider is one module here and one entry under `providers` in
// assets/ai/routing.json.

import { anthropic } from './anthropic.ts';
import type { AiProvider } from './types.ts';

export const providers: Record<string, AiProvider> = { [anthropic.id]: anthropic };

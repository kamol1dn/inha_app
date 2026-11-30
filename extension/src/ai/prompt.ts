// The system prompt, as the shared file has it (build.mjs loads .md as text).
// Kept apart so the tests, which run without the bundler, can hand the loop their own.

import system from '../../../assets/ai/system.md';

export const systemPrompt: string = system;

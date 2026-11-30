// esbuild imports .css files as text (loader 'text' in build.mjs).
declare module '*.css' {
  const css: string;
  export default css;
}

// And .md files (Ask AI's system prompt, assets/ai/system.md).
declare module '*.md' {
  const text: string;
  export default text;
}

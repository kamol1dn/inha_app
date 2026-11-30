// The little Markdown Ask AI answers use (docs/AI.md, The loop): paragraphs,
// bullet and numbered lists, bold, italics and inline code. Drawn as elements,
// never as HTML, so nothing in an answer can run or load anything.

import type { ComponentChildren } from 'preact';

/** **bold**, *italic*, `code` within a line. */
export function inline(text: string): ComponentChildren[] {
  const out: ComponentChildren[] = [];
  const re = /(\*\*[^*]+\*\*|`[^`]+`|\*[^*\s][^*]*\*|_[^_\s][^_]*_)/g;
  let at = 0;
  for (const m of text.matchAll(re)) {
    if (m.index! > at) out.push(text.slice(at, m.index));
    const t = m[0];
    if (t.startsWith('**')) out.push(<strong>{t.slice(2, -2)}</strong>);
    else if (t.startsWith('`')) out.push(<code>{t.slice(1, -1)}</code>);
    else out.push(<em>{t.slice(1, -1)}</em>);
    at = m.index! + t.length;
  }
  if (at < text.length) out.push(text.slice(at));
  return out;
}

const bullet = /^\s*[-*•]\s+/;
const numbered = /^\s*\d+[.)]\s+/;

export function Markdown({ text }: { text: string }) {
  const blocks: ComponentChildren[] = [];
  const lines = text.replace(/\r\n/g, '\n').split('\n');
  let para: string[] = [];
  const flush = () => {
    if (para.length) blocks.push(<p>{para.flatMap((l, i) => (i ? [<br />, ...inline(l)] : inline(l)))}</p>);
    para = [];
  };
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (!line.trim()) {
      flush();
      continue;
    }
    const list = bullet.test(line) ? bullet : numbered.test(line) ? numbered : null;
    if (list) {
      flush();
      const items: string[] = [];
      while (i < lines.length && list.test(lines[i])) items.push(lines[i++].replace(list, ''));
      i--;
      blocks.push(list === bullet ? <ul>{items.map((t) => <li>{inline(t)}</li>)}</ul> : <ol>{items.map((t) => <li>{inline(t)}</li>)}</ol>);
      continue;
    }
    // A heading reads as a bold line: answers are too short for headings.
    const heading = /^#{1,6}\s+(.*)$/.exec(line);
    if (heading) {
      flush();
      blocks.push(<p><strong>{inline(heading[1])}</strong></p>);
      continue;
    }
    para.push(line);
  }
  flush();
  return <div class="md">{blocks}</div>;
}

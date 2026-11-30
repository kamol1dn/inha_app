// Ask AI's part of Settings (docs/AI.md, Privacy and Permissions): the
// one-time notice, the key, what it may read or do, and the model. Also shown
// on Ask AI itself until it is set up.

import { useEffect, useRef, useState } from 'preact/hooks';
import { hasAiHost, requestAiHost } from '../../core/permissions.ts';
import { call } from '../../core/rpc.ts';
import { aiScopes, writeSettings, type AiScope, type AiSettings, type AiTierChoice, type Snapshot } from '../../core/store.ts';
import type { Status } from '../../data/status.ts';
import { providerMeta, tiers } from '../../ai/contract.ts';
import { Dialog, StatusLine } from '../common.tsx';

export const aiNotice =
  "Ask AI is experimental. Your questions, and the parts of your data you allow below, are sent to Anthropic using your API key, and Anthropic's API usage is billed to that key. Answers can be wrong: check anything important in the app itself. You are responsible for what you ask, what you allow it to read, and what you do with its answers.";

const scopeWords: Record<AiScope, [string, string]> = {
  study: ['Schedule, deadlines, attendance and exams', 'Your timetable, what is due, absences against your limits'],
  grades: ['Grades and scores', 'GPA and courses from INS, marks from eClass'],
  mail: ['Mail', 'Search your university mail and read messages'],
  actions: ['Actions, after you confirm', 'Draft a mail for you to send, or mark a deadline done'],
};

const tierWords: Record<Exclude<AiTierChoice, 'auto'>, string> = { fast: 'quick lookups', balanced: 'everyday questions', deep: 'plans and hard questions' };

const save = (ai: AiSettings, patch: Partial<AiSettings>) => writeSettings({ ai: { ...ai, ...patch } });

/** The key: saved sealed in the worker, after the browser lets the extension reach the provider. */
function KeyField({ snap }: { snap: Snapshot }) {
  const { ai } = snap.settings;
  const meta = providerMeta(ai.provider);
  const saved = snap.aiKeys.includes(ai.provider);
  const [key, setKey] = useState('');
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState<{ status: Status; text: string } | null>(null);
  const [removing, setRemoving] = useState(false);
  const [blocked, setBlocked] = useState(false);
  useEffect(() => {
    if (saved) void hasAiHost(ai.provider).then((ok) => setBlocked(!ok));
  }, [saved, ai.provider]);

  const submit = async (e: Event) => {
    e.preventDefault();
    setBusy(true);
    setResult(null);
    try {
      // Asked for inside the click, before anything else is awaited.
      if (!(await requestAiHost(ai.provider))) {
        setResult({ status: 'danger', text: `The browser didn't let the extension reach ${meta.label}, so the key wasn't saved.` });
        return;
      }
      await call('aiSaveKey', ai.provider, key.trim());
      setKey('');
      setBlocked(false);
      setResult(
        key.trim().startsWith(meta.keyPrefix)
          ? { status: 'ok', text: 'Key saved.' }
          : { status: 'warning', text: `Saved, but ${meta.label} keys usually start with ${meta.keyPrefix}. Check that it's the right one.` },
      );
    } catch {
      setResult({ status: 'danger', text: "Couldn't save the key." });
    } finally {
      setBusy(false);
    }
  };

  const allow = async () => {
    if (await requestAiHost(ai.provider)) setBlocked(false);
  };

  return (
    <>
      {saved && (
        <div style={{ margin: '8px 0', display: 'flex', alignItems: 'center', gap: '12px', flexWrap: 'wrap' }}>
          {blocked ? <StatusLine status="warning">Key saved, but the browser doesn't let the extension reach {meta.label}.</StatusLine> : <StatusLine status="ok">{meta.label} key saved</StatusLine>}
          {blocked && <button class="btn" onClick={allow}>Allow access</button>}
          <button class="btn danger" onClick={() => setRemoving(true)}>Remove key</button>
        </div>
      )}
      <form class="login-grid ai-key" onSubmit={submit}>
        <div class="field">
          <label for="ai-key">{meta.label} API key</label>
          <input id="ai-key" class="input" type="password" autoComplete="off" spellcheck={false} value={key} placeholder={saved ? 'Saved' : `${meta.keyPrefix}…`} onInput={(e) => setKey((e.target as HTMLInputElement).value)} required />
        </div>
        <button class="btn filled" disabled={busy || !key.trim()}>{busy ? 'Saving…' : saved ? 'Replace' : 'Save'}</button>
      </form>
      <p class="t-bm muted" style={{ margin: 0 }}>
        Make one at <a href={meta.keyUrl} target="_blank" rel="noreferrer">{new URL(meta.keyUrl).host}</a>. It stays in this browser, encrypted, and is sent only to {meta.label}.
      </p>
      {result && <StatusLine status={result.status}>{result.text}</StatusLine>}
      {removing && (
        <Dialog title="Remove the API key?" onClose={() => setRemoving(false)}>
          <p class="t-bm" style={{ margin: 0 }}>Ask AI stops working until you add a key again. Your settings stay.</p>
          <div class="actions">
            <button class="btn" onClick={() => setRemoving(false)}>Cancel</button>
            <button
              class="btn danger"
              onClick={() => {
                setRemoving(false);
                setResult(null);
                void call('aiClearKey', ai.provider);
              }}
            >
              Remove
            </button>
          </div>
        </Dialog>
      )}
    </>
  );
}

/** Everything Ask AI keeps in Settings, as one section. */
export function AiSettingsSection({ snap }: { snap: Snapshot }) {
  const { ai } = snap.settings;
  const meta = providerMeta(ai.provider);
  const box = useRef<HTMLElement>(null);
  // #/settings/ai, from Ask AI, lands here.
  useEffect(() => {
    if (/\/settings\/ai\b/.test(location.hash)) box.current?.scrollIntoView?.({ block: 'start' });
  }, []);

  return (
    <section class="section" id="ai" ref={box}>
      <h2>
        Ask AI <span class="tag">Experimental</span>
      </h2>
      {!ai.acknowledged ? (
        <>
          <p class="t-bm" style={{ margin: '4px 0 0' }}>{aiNotice}</p>
          <button class="btn filled" style={{ marginTop: '12px' }} onClick={() => save(ai, { acknowledged: true })}>I understand</button>
        </>
      ) : (
        <>
          <p class="t-bm muted" style={{ margin: 0 }}>Questions go to {meta.label} with your own API key. Nothing goes to us.</p>
          <KeyField snap={snap} />

          <h3 class="ai-sub">What Ask AI may use</h3>
          <label class="check">
            <input type="radio" name="ai-mode" checked={ai.mode === 'auto'} onChange={() => save(ai, { mode: 'auto' })} />
            <span>
              <span class="t-bl">Auto</span>
              <br />
              <span class="t-bm muted">Everything below</span>
            </span>
          </label>
          <label class="check">
            <input type="radio" name="ai-mode" checked={ai.mode === 'custom'} onChange={() => save(ai, { mode: 'custom' })} />
            <span>
              <span class="t-bl">Custom</span>
              <br />
              <span class="t-bm muted">Only what you tick</span>
            </span>
          </label>
          {ai.mode === 'custom' && (
            <div class="ai-scopes">
              {aiScopes.map((s) => (
                <label class="check" key={s}>
                  <input
                    type="checkbox"
                    checked={ai.scopes.includes(s)}
                    onChange={(e) => save(ai, { scopes: (e.target as HTMLInputElement).checked ? aiScopes.filter((x) => x === s || ai.scopes.includes(x)) : ai.scopes.filter((x) => x !== s) })}
                  />
                  <span>
                    <span class="t-bl">{scopeWords[s][0]}</span>
                    <br />
                    <span class="t-bm muted">{scopeWords[s][1]}</span>
                  </span>
                </label>
              ))}
            </div>
          )}

          <div class="field" style={{ maxWidth: '320px' }}>
            <label for="ai-model">Model</label>
            <select id="ai-model" class="input" value={ai.model} onChange={(e) => save(ai, { model: (e.target as HTMLSelectElement).value as AiTierChoice })}>
              <option value="auto">Auto: picked for each question</option>
              {tiers.map((t) => (
                <option key={t} value={t}>
                  Always {meta.tiers[t].label}, for {tierWords[t]}
                </option>
              ))}
            </select>
          </div>
        </>
      )}
    </section>
  );
}

// The sites the worker talks to. Chrome grants them at install. Firefox and Zen
// can leave them off (always for a temporary add-on), and then every request
// fails as if the connection were down, so Welcome and Settings ask for them.

export const hostOrigins = [
  'https://eclass.inha.ac.kr/*',
  'https://ins.inha.uz/*',
  'https://mail.inha.uz/*',
  'https://iut.edupage.org/*',
];

/** The sites not granted right now. None where the browser can't say. */
export async function missingHosts(): Promise<string[]> {
  if (!chrome.permissions?.contains) return [];
  const held = await Promise.all(hostOrigins.map((o) => chrome.permissions.contains({ origins: [o] }).catch(() => true)));
  return hostOrigins.filter((_, i) => !held[i]);
}

/** Asks the browser for every site. Only works inside a click. True when granted. */
export const requestHosts = (): Promise<boolean> => chrome.permissions.request({ origins: hostOrigins });

// ---- Ask AI: asked for only when the student saves a key, so nobody else sees the prompt ----

/** Where each Ask AI provider's API lives. */
export const aiOrigins: Record<string, string[]> = { anthropic: ['https://api.anthropic.com/*'] };

/**
 * What Firefox calls the data Ask AI sends: eClass's content (deadlines, marks)
 * on top of the mail and logins the add-on already declares (manifest.ts).
 */
export const aiDataCollection = ['websiteContent'];

const isFirefox = () => !!(chrome.runtime.getManifest() as { browser_specific_settings?: unknown }).browser_specific_settings;

export async function hasAiHost(provider: string): Promise<boolean> {
  if (!chrome.permissions?.contains) return true;
  return chrome.permissions.contains({ origins: aiOrigins[provider] ?? [] }).catch(() => false);
}

/** Asks for the provider's site (and, on Firefox, for sending eClass's content there). Only works inside a click. */
export function requestAiHost(provider: string): Promise<boolean> {
  if (!chrome.permissions?.request) return Promise.resolve(true);
  const ask = { origins: aiOrigins[provider] ?? [], ...(isFirefox() ? { data_collection: aiDataCollection } : {}) };
  return chrome.permissions.request(ask as chrome.permissions.Permissions);
}

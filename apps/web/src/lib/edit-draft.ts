// A late acknowledgement must never erase a newer edit (including edits from another tab).
export type Draft = { body: string; title: string; base: string };
export function draftKey(owner: string | undefined, area: 'report' | 'notes', id: string) {
  return owner ? ['vital:edit:v1', encodeURIComponent(owner), area, encodeURIComponent(id)].join(':') : '';
}

export function readDraft(key: string): Draft | null {
  if (!key) return null;
  try {
    const item: unknown = JSON.parse(localStorage.getItem(key) ?? 'null');
    if (item && typeof item === 'object' &&
        'body' in item && typeof item.body === 'string' &&
        'title' in item && typeof item.title === 'string' &&
        'base' in item && typeof item.base === 'string') {
      return { body: item.body, title: item.title, base: item.base };
    }
  } catch { /* Storage may be disabled. Editing and explicit saves still work. */ }
  return null;
}

export function writeDraft(key: string, value: Draft): boolean {
  if (!key) return false;
  try {
    localStorage.setItem(key, JSON.stringify(value));
    return true;
  } catch { return false; }
}

export function settleDraft(key: string, sent: Draft, next?: Draft): void {
  if (!key) return;
  try {
    if (localStorage.getItem(key) !== JSON.stringify(sent)) return;
    if (next) writeDraft(key, next);
    else localStorage.removeItem(key);
  } catch { /* A stale draft is compared with the server again on reopen. */ }
}

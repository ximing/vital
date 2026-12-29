import type { InboxItem, ReportListItem, SyncChanges, SyncHead, Task } from '@vital/dto';

export function syncEventsUrl(
  baseUrl: string,
  loc: { protocol: string; host: string } = globalThis.location,
): string {
  if (baseUrl === '') {
    const proto = loc.protocol === 'https:' ? 'wss:' : 'ws:';
    return `${proto}//${loc.host}/api/v1/sync/events`;
  }
  const url = new URL('/api/v1/sync/events', baseUrl.endsWith('/') ? baseUrl : `${baseUrl}/`);
  url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
  return url.toString();
}

export function syncHeadMoved(prev: SyncHead | null, next: SyncHead): boolean {
  if (prev === null) return true;
  return (
    prev.tasksMaxUpdatedAt !== next.tasksMaxUpdatedAt ||
    prev.inboxMaxUpdatedAt !== next.inboxMaxUpdatedAt ||
    prev.reportsMaxUpdatedAt !== next.reportsMaxUpdatedAt ||
    prev.revision !== next.revision
  );
}

/** Max `updatedAt` across a page. Do not use as a sync cursor — same-ms rows are skipped. */
export function latestUpdatedAt(
  changes: Pick<SyncChanges, 'tasks' | 'inbox' | 'reports'>,
): string | null {
  let max = 0;
  let iso: string | null = null;
  for (const row of [...changes.tasks, ...changes.inbox, ...changes.reports]) {
    const t = Date.parse(row.updatedAt);
    if (Number.isFinite(t) && t > max) {
      max = t;
      iso = row.updatedAt;
    }
  }
  return iso;
}

/** Server-issued cursor. Falls back to the old timestamp heuristic for mixed-version deploys. */
export function nextSyncSince(
  page: Pick<SyncChanges, 'nextSince' | 'truncated' | 'serverTime' | 'tasks' | 'inbox' | 'reports'>,
): string {
  if (typeof page.nextSince === 'string' && page.nextSince.length > 0) return page.nextSince;
  return page.truncated ? (latestUpdatedAt(page) ?? page.serverTime) : page.serverTime;
}

/** Sync/list payloads omit the article body. Keep a cached body when the incoming row has none. */
export function coalesceInboxBody(prev: InboxItem | undefined, incoming: InboxItem): InboxItem {
  if (!prev) return incoming;
  const incomingHasBody =
    incoming.contentJson !== null ||
    (incoming.extractedText != null && incoming.extractedText !== '');
  if (incomingHasBody) return incoming;
  if (prev.contentJson === null && prev.extractedText == null) return incoming;
  return { ...incoming, contentJson: prev.contentJson, extractedText: prev.extractedText };
}

function upsertById<T extends { id: string }>(items: T[], next: T): T[] {
  const idx = items.findIndex((row) => row.id === next.id);
  if (idx < 0) return [next, ...items];
  const copy = items.slice();
  copy[idx] = next;
  return copy;
}

export function mergeTasksIntoList(
  items: Task[],
  changes: Task[],
  listIds?: string | readonly string[],
): Task[] {
  let next = items;
  const ids = listIds === undefined ? undefined : typeof listIds === 'string' ? [listIds] : [...listIds];
  const smart = ids?.length === 1 && (ids[0]?.startsWith('smart:') ?? false);
  for (const task of changes) {
    const idx = next.findIndex((row) => row.id === task.id);
    if (task.deletedAt) {
      if (idx >= 0) next = next.filter((row) => row.id !== task.id);
      continue;
    }
    if (ids && !smart && !ids.includes(task.listId)) {
      if (idx >= 0) next = next.filter((row) => row.id !== task.id);
      continue;
    }
    if (idx < 0) {
      if (smart) continue;
      next = [task, ...next];
      continue;
    }
    const copy = next.slice();
    copy[idx] = task;
    next = copy;
  }
  return next;
}

export function mergeInboxItems(items: InboxItem[], changes: InboxItem[]): InboxItem[] {
  if (changes.length === 0) return items;
  // Map keeps updated rows in place. Reverse once so new rows prepend in arrival order.
  const rows = new Map<string, InboxItem>();
  for (const item of items.slice().reverse()) rows.set(item.id, item);
  for (const item of changes) {
    if (item.deletedAt || item.status === 'archived') rows.delete(item.id);
    else rows.set(item.id, coalesceInboxBody(rows.get(item.id), item));
  }
  return [...rows.values()].reverse();
}

export function mergeReportListItems(
  items: ReportListItem[],
  changes: ReportListItem[],
): ReportListItem[] {
  let next = items;
  for (const item of changes) next = upsertById(next, item);
  return next;
}

import type { QueryClient } from '@tanstack/react-query';
import { nextSyncSince, syncEventsUrl, syncHeadMoved } from '@vital/api-client';
import type { SyncChanges, SyncHead } from '@vital/dto';
import { client, tokenStore } from '@/api/client';
import { browserNotify } from '@/features/notify/browser-notify.service';
import { applySyncChanges } from './apply-changes';

import { checkHead, publishHead, setPushReady, watchHead } from './heads';
const MAX_PAGES = 8;

let running = false;
let unwatch: (() => void) | undefined;
let epoch = 0;
let requested = false;
let retry: ReturnType<typeof setTimeout> | undefined;
let reconnectTimer: ReturnType<typeof setTimeout> | null = null;
let socket: WebSocket | null = null;
let since: string | null = null;
let prevHead: SyncHead | null = null;
let qc: QueryClient | null = null;
let inFlight: Promise<void> | null = null;
let backoff = 1_000;

function eventsUrl(): string {
  return syncEventsUrl('');
}

async function pullChanges(): Promise<void> {
  if (!running || !qc) return;
  if (inFlight) {
    requested = true;
    return inFlight;
  }
  const owner = epoch;
  const target = qc;
  clearTimeout(retry);
  const pull = (async () => {
    const seen = new Set<string>();
    // Commit the head only after a complete page chain. Yield between batches.
    let cursor = since ?? new Date(Date.now() - 30_000).toISOString();
    while (running && epoch === owner) {
      let page = await client.syncChanges({ since: cursor });
      if (owner !== epoch) return;
      const batch: SyncChanges = {
        ...page, tasks: [...page.tasks], inbox: [...page.inbox], reports: [...page.reports],
      };
      for (let i = 1; ; i++) {
        const next = nextSyncSince(page);
        if (page.truncated && (!next || next === cursor || seen.has(next))) throw new Error('Invalid sync cursor');
        cursor = next;
        if (!page.truncated || i === MAX_PAGES) break;
        seen.add(cursor);
        page = await client.syncChanges({ since: cursor });
        if (owner !== epoch) return;
        batch.tasks.push(...page.tasks);
        batch.inbox.push(...page.inbox);
        batch.reports.push(...page.reports);
      }
      applySyncChanges(target, batch);
      since = cursor;
      if (!page.truncated) {
        prevHead = page.head;
        publishHead(page.head);
        browserNotify().scan();
        break;
      }
      seen.add(cursor);
      await new Promise((resolve) => setTimeout(resolve, 25));
    }
  })().catch(() => {
    if (epoch !== owner) return;
    prevHead = null;
    retry = setTimeout(() => void pullChanges(), 5000);
  }).finally(() => {
    if (epoch !== owner) return;
    inFlight = null;
    if (requested) {
      requested = false;
      void pullChanges();
    }
  });
  inFlight = pull;
  return pull;
}

function scheduleReconnect(): void {
  if (!running || reconnectTimer) return;
  const delay = backoff;
  backoff = Math.min(backoff * 2, 15_000);
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    connectWs();
  }, delay);
}

function connectWs(): void {
  if (!running || socket || typeof WebSocket === 'undefined') return;
  let ws: WebSocket;
  try {
    ws = new WebSocket(eventsUrl());
  } catch {
    scheduleReconnect();
    return;
  }
  socket = ws;
  ws.addEventListener('open', () => {
    if (socket !== ws) return;
    void Promise.resolve(tokenStore.getAccessToken()).then((token) => {
      if (socket !== ws || ws.readyState !== WebSocket.OPEN) return;
      if (!token) {
        ws.close();
        return;
      }
      ws.send(JSON.stringify({ type: 'hello', token }));
    });
  });
  ws.addEventListener('message', (ev) => {
    if (socket !== ws) return;
    let parsed: unknown;
    try {
      parsed = JSON.parse(String(ev.data)) as unknown;
    } catch {
      return;
    }
    if (typeof parsed !== 'object' || parsed === null) return;
    const type = (parsed as { type?: unknown }).type;
    if (type === 'ready') {
      setPushReady(true);
      backoff = 1_000;
      void pullChanges().catch(() => undefined);
      return;
    }
    if (type === 'notify') {
      browserNotify().showPush(parsed);
      return;
    }
    if (type === 'invalidate') void pullChanges().catch(() => undefined);
  });
  ws.addEventListener('close', () => {
    if (socket !== ws) return;
    socket = null;
    setPushReady(false);
    if (running) scheduleReconnect();
  });
  ws.addEventListener('error', () => {
    ws.close();
  });
}

function onVisibility(): void {
  if (document.visibilityState === 'visible') void pullChanges().catch(() => undefined);
}

function onOnline(): void {
  void checkHead();
  if (!socket) connectWs();
}

export function startSync(queryClient: QueryClient): void {
  if (running) return;
  running = true;
  qc = queryClient;
  backoff = 1_000;
  void pullChanges().catch(() => undefined);
  unwatch = watchHead((head) => {
    if (since === null || syncHeadMoved(prevHead, head)) void pullChanges();
  }, false);
  connectWs();
  window.addEventListener('online', onOnline);
  document.addEventListener('visibilitychange', onVisibility);
}

export function stopSync(): void {
  running = false;
  qc = null;
  since = null;
  prevHead = null;
  inFlight = null;
  backoff = 1_000;
  epoch++;
  requested = false;
  clearTimeout(retry);
  unwatch?.();
  unwatch = undefined;
  setPushReady(false);
  if (reconnectTimer) clearTimeout(reconnectTimer);
  reconnectTimer = null;
  if (socket) {
    const live = socket;
    socket = null;
    live.close();
  }
  if (typeof window !== 'undefined') {
    window.removeEventListener('online', onOnline);
    document.removeEventListener('visibilitychange', onVisibility);
  }
}

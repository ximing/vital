import type { SyncHead } from '@vital/dto';
import { client } from '@/api/client';

type Listener = (head: SyncHead) => void;
const listeners = new Set<Listener>();
let latest: SyncHead | null = null;
let poll: ReturnType<typeof setInterval> | undefined;
let pushReady = false;
let foregroundCheck = 0;
let generation = 0;
let busy = false;

export function setPushReady(ready: boolean) {
  pushReady = ready;
}

export function publishHead(head: SyncHead) {
  latest = head;
  foregroundCheck = Date.now();
  for (const listener of listeners) listener(head);
}

export async function checkHead(): Promise<void> {
  if (busy || !listeners.size) return;
  const epoch = generation;
  const baseline = latest;
  busy = true;
  try {
    const head = await client.syncHead();
    if (epoch === generation && baseline === latest) publishHead(head);
  } catch {
    foregroundCheck = 0;
  } finally {
    if (epoch === generation) busy = false;
  }
}

// Reports and the sync engine share both push watermarks and one fallback poll.
export function watchHead(listener: Listener, prime = true): () => void {
  listeners.add(listener);
  if (prime) {
    if (latest) listener(latest);
    else void checkHead();
  }
  poll ??= setInterval(() => {
    if (document.visibilityState === 'hidden') return;
    if (!pushReady || Date.now() - foregroundCheck >= 60_000) void checkHead();
  }, 5_000);
  return () => {
    listeners.delete(listener);
    if (listeners.size) return;
    clearInterval(poll);
    poll = undefined;
    latest = null;
    busy = false;
    pushReady = false;
    foregroundCheck = 0;
    generation++;
  };
}

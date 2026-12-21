export type ToastAction = { label: string; onPress: () => void };

export type ToastItem = {
  message: string;
  detail?: string;
  tone?: 'pending' | 'success' | 'error';
  action?: ToastAction;
  durationMs?: number;
};

type ToastHostHandle = {
  show: (item: ToastItem) => void;
  clear: () => void;
};

const hosts: ToastHostHandle[] = [];
let current: ToastItem | null = null;

function activeHost() {
  return hosts[hosts.length - 1];
}

/** A native task sheet sits above the app window, including its toast layer. */
export function bindToastHost(h: ToastHostHandle): () => void {
  activeHost()?.clear();
  hosts.push(h);
  if (current) h.show(current);
  return () => {
    const index = hosts.indexOf(h);
    if (index === -1) return;
    hosts.splice(index, 1);
    if (!hosts.length) current = null;
    else if (index === hosts.length && current) activeHost()?.show(current);
  };
}

function showToast(input: ToastItem | string): void {
  const host = activeHost();
  if (!host) return;
  current = typeof input === 'string' ? { message: input } : input;
  host.show(current);
}

export const toast = Object.assign(showToast, {
  show: showToast,
  /** A late confirmation must not take another task's undo button. */
  replace(previous: ToastItem, next: ToastItem): void {
    if (current === previous) showToast(next);
  },
  clear(item?: ToastItem): void {
    if (item && current !== item) return;
    current = null;
    activeHost()?.clear();
  },
});

export const UNDO_MS = 5000;

/** Follow the cursor to completion. Never turn a stuck server into a successful partial list. */
export async function fetchAllPages<T>(
  loadPage: (cursor: string | undefined) => Promise<{
    items: readonly T[];
    nextCursor: string | null;
  }>,
  options: { signal?: AbortSignal; firstCursor?: string; onFirst?: (items: T[]) => void } = {},
): Promise<T[]> {
  const items: T[] = [];
  const cursors = new Set<string>();
  const index = new Map<string, number>();
  let cursor = options.firstCursor;
  for (;;) {
    options.signal?.throwIfAborted();
    if (cursor !== undefined) {
      if (!cursor || cursors.has(cursor)) throw new Error('Invalid page cursor');
      cursors.add(cursor);
    }
    const page = await loadPage(cursor);
    options.signal?.throwIfAborted();
    for (const item of page.items) {
      if (item && typeof item === 'object' && 'id' in item && typeof item.id === 'string') {
        const position = index.get(item.id);
        if (position !== undefined) {
          const prev = items[position];
          if (prev && typeof prev === 'object' && 'updatedAt' in prev &&
              'updatedAt' in item && String(item.updatedAt) > String(prev.updatedAt)) items[position] = item;
          continue;
        }
        index.set(item.id, items.length);
      }
      items.push(item);
    }
    if (page.nextCursor === null) return items;
    if (cursor === undefined) options.onFirst?.(items.slice());
    cursor = page.nextCursor;
  }
}

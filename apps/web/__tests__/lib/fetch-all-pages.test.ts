import { describe, expect, it, vi } from 'vitest';
import { fetchAllPages } from '@/lib/fetch-all-pages';

describe('fetchAllPages', () => {
  it('walks cursors until nextCursor is null', async () => {
    const loadPage = vi
      .fn()
      .mockResolvedValueOnce({ items: [1, 2], nextCursor: 'c1' })
      .mockResolvedValueOnce({ items: [3], nextCursor: null });

    await expect(fetchAllPages(loadPage)).resolves.toEqual([1, 2, 3]);
    expect(loadPage).toHaveBeenCalledTimes(2);
    expect(loadPage).toHaveBeenNthCalledWith(1, undefined);
    expect(loadPage).toHaveBeenNthCalledWith(2, 'c1');
  });

  it('rejects repeated cursors without returning a partial result', async () => {
    const page = vi.fn(async () => ({ items: [1], nextCursor: 'stuck' }));
    await expect(fetchAllPages(page)).rejects.toThrow('cursor');
    expect(page).toHaveBeenCalledTimes(2);
  });

  it('includes page 21, previews the first one and keeps newer duplicate rows', async () => {
    const first = vi.fn();
    const result = await fetchAllPages(async (cursor) => {
      const n = Number(cursor ?? '0');
      const row = { id: String(n), updatedAt: '2026-12-02' };
      return { items: n === 20 ? [row, { id: '0', updatedAt: '2026-12-01' }] : [row],
        nextCursor: n < 20 ? String(n + 1) : null };
    }, { onFirst: first });
    expect(result).toHaveLength(21);
    expect(result[0]?.updatedAt).toBe('2026-12-02');
    expect(first).toHaveBeenCalledWith([result[0]]);
  });

  it('does not fetch the next page after cancellation', async () => {
    const controller = new AbortController();
    const load = vi.fn(async () => {
      controller.abort();
      return { items: [1], nextCursor: 'next' };
    });
    await expect(fetchAllPages(load, { signal: controller.signal })).rejects.toThrow();
    expect(load).toHaveBeenCalledTimes(1);
  });
});

import { ApiError } from '@vital/api-client';
import type { CompleteTaskResponse, Task } from '@vital/dto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { client } from '../../../src/lib/api';
import { copy } from '../../../src/lib/copy';
import { bindToastHost, UNDO_MS, type ToastItem } from '../../../src/components/toast';
import { toggleComplete } from '../../../src/features/todos/complete';
import { patchTask, subscribeTaskMutations, taskWrites } from '../../../src/lib/task-mutations';

vi.mock('../../../src/lib/api', () => ({
  client: { completeTask: vi.fn(), uncompleteTask: vi.fn(), patchTask: vi.fn() },
}));

const task = {
  id: 'a',
  title: '整理笔记',
  status: 'doing',
  completedAt: null,
  priority: 3,
  pinned: false,
} as Task;
const done = {
  ...task,
  status: 'done',
  completedAt: '2026-12-01T00:00:00Z',
  completionId: 'c1',
} as Task;

describe('mobile task writes', () => {
  const messages: ToastItem[] = [];
  beforeEach(() => {
    messages.length = 0;
    return bindToastHost({ show: (item) => messages.push(item), clear: vi.fn() });
  });
  afterEach(() => vi.clearAllMocks());

  it('keeps feedback and undo visible when a native task sheet opens and closes', async () => {
    vi.mocked(client.completeTask).mockResolvedValueOnce({
      task: done,
      undo: { completionId: 'c1' },
    });
    const result = toggleComplete(task, vi.fn());
    const sheet = vi.fn();
    const close = bindToastHost({ show: sheet, clear: vi.fn() });
    try {
      expect(sheet).toHaveBeenCalledWith(messages[0]);
      await result;
      expect(sheet).toHaveBeenLastCalledWith(expect.objectContaining({ tone: 'success' }));
      expect(messages).toHaveLength(1);
    } finally {
      close();
    }
    expect(messages[1]?.tone).toBe('success');
    expect(messages[1]?.action?.label).toBe(copy.actions.undo);
  });

  it('shows completion before the response and restores the original status on failure', async () => {
    const update = vi.fn();
    const refresh = vi.fn();
    const unsubscribe = subscribeTaskMutations(refresh);
    vi.mocked(client.completeTask).mockRejectedValueOnce(
      new ApiError(0, 'NETWORK_ERROR', 'offline'),
    );
    const result = toggleComplete(task, update);
    expect(messages[0]).toMatchObject({ tone: 'pending', detail: task.title });
    expect(update).toHaveBeenLastCalledWith(
      expect.objectContaining({ status: 'done', completedAt: expect.any(String) }),
    );
    expect(await result).toBe(false);
    expect(update).toHaveBeenLastCalledWith(task);
    expect(messages.map((msg) => msg.tone)).toEqual(['pending', 'error']);
    expect(messages[1]?.message).toBe(copy.toast.completeFailed);
    expect(messages[1]?.detail).toContain(copy.toast.networkError);
    expect(messages[1]?.action).toBeUndefined();
    expect(refresh).not.toHaveBeenCalled();
    unsubscribe();
  });

  it('ignores a repeat press on the same open row while its completion is pending', async () => {
    vi.mocked(client.completeTask).mockResolvedValueOnce({
      task: done,
      undo: { completionId: 'c1' },
    });
    const first = toggleComplete(task, vi.fn());
    const duplicate = toggleComplete(task, vi.fn());
    expect(await first).toBe(true);
    expect(await duplicate).toBe(false);
    expect(client.completeTask).toHaveBeenCalledTimes(1);
    expect(messages.map((msg) => msg.tone)).toEqual(['pending', 'success']);
  });

  it('confirms the latest tap and keeps its undo available when requests finish out of order', async () => {
    const other = { ...task, id: 'b', title: '预约会议' };
    let finishFirst!: (res: CompleteTaskResponse) => void;
    vi.mocked(client.completeTask)
      .mockReturnValueOnce(
        new Promise((resolve) => {
          finishFirst = resolve;
        }),
      )
      .mockResolvedValueOnce({
        task: { ...done, id: other.id, title: other.title },
        undo: { completionId: 'c2' },
      });
    vi.mocked(client.uncompleteTask).mockResolvedValueOnce(other);
    const first = toggleComplete(task, vi.fn());
    const second = toggleComplete(other, vi.fn());
    expect(messages.map((msg) => msg.tone)).toEqual(['pending', 'pending']);
    await second;
    finishFirst({ task: done, undo: { completionId: 'c1' } });
    await first;
    expect(messages).toHaveLength(3);
    expect(messages[2]).toMatchObject({
      tone: 'success',
      message: copy.actions.completed,
      detail: other.title,
      durationMs: UNDO_MS,
    });
    messages[2]?.action?.onPress();
    expect(client.uncompleteTask).toHaveBeenCalledWith(other.id, { completionId: 'c2' });
    await vi.waitFor(() => expect(messages[4]?.message).toBe(copy.toast.reopened));
  });

  it('queues a second tap behind completion, and rolls a failed undo back to the confirmed row', async () => {
    let row = task;
    const update = (next: Task) => {
      row = next;
    };
    vi.mocked(client.completeTask).mockResolvedValueOnce({
      task: done,
      undo: { completionId: 'c1' },
    });
    vi.mocked(client.uncompleteTask).mockRejectedValueOnce(new Error('offline'));
    const first = toggleComplete(row, update);
    const second = toggleComplete(row, update);
    expect(row.status).toBe('todo');
    expect(client.uncompleteTask).not.toHaveBeenCalled();
    expect(await first).toBe(true);
    expect(await second).toBe(false);
    expect(client.uncompleteTask).toHaveBeenCalledWith('a', { completionId: 'c1' });
    expect(row).toEqual(done);
    expect(messages.map((msg) => msg.tone)).toEqual(['pending', 'pending', 'error']);
    expect(messages[2]?.message).toBe(copy.toast.reopenFailed);
  });

  it('offers undo while the request is pending and updates a newly opened view on rollback', async () => {
    const update = vi.fn();
    vi.mocked(client.completeTask).mockRejectedValueOnce(new Error('offline'));
    const pending = toggleComplete(task, update);
    expect(messages[0]?.action).toBeDefined();
    const sheet = vi.fn();
    expect(taskWrites.current(task, sheet).status).toBe('done');
    messages[0]?.action?.onPress();
    expect(update).toHaveBeenLastCalledWith(expect.objectContaining({ status: 'todo' }));
    await pending;
    await vi.waitFor(() => expect(sheet).toHaveBeenLastCalledWith(task));
    expect(client.uncompleteTask).not.toHaveBeenCalled();
  });

  it('uses the undo token for a recurring task even when the server moves it forward', async () => {
    const repeat = { ...task, dueAt: '2026-12-01T00:00:00Z', recurrenceKind: 'daily' } as Task;
    const next = { ...repeat, status: 'todo', dueAt: '2026-12-02T00:00:00Z' } as Task;
    vi.mocked(client.completeTask).mockResolvedValueOnce({
      task: next,
      undo: { completionId: 'repeat' },
    });
    vi.mocked(client.uncompleteTask).mockResolvedValueOnce(repeat);
    const update = vi.fn();
    await toggleComplete(repeat, update);
    expect(update).toHaveBeenLastCalledWith(next);
    expect(messages[1]?.message).toBe(copy.toast.completedOnce);
    messages[1]?.action?.onPress();
    expect(client.uncompleteTask).toHaveBeenCalledWith('a', { completionId: 'repeat' });
    expect(update).toHaveBeenLastCalledWith(expect.objectContaining({ dueAt: repeat.dueAt }));
    await vi.waitFor(() => expect(update).toHaveBeenLastCalledWith(repeat));
  });

  it('keeps a later pin when the preceding priority change fails', async () => {
    const update = vi.fn();
    vi.mocked(client.patchTask)
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValueOnce({ ...task, pinned: true });
    const first = patchTask(task, { priority: 0 }, update);
    const second = patchTask(task, { pinned: true }, update);
    expect(update).toHaveBeenLastCalledWith({ ...task, priority: 0, pinned: true });
    expect(client.patchTask).toHaveBeenCalledTimes(1);
    await expect(first).rejects.toThrow('offline');
    await second;
    expect(update).toHaveBeenLastCalledWith({ ...task, pinned: true });
  });
});

import type { Task } from '@vital/dto';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { client } from '../../../src/lib/api';
import { bindToastHost, type ToastItem } from '../../../src/components/toast';
import { toggleComplete } from '../../../src/features/todos/complete';
import { patchTask, subscribeTaskMutations, taskWrites } from '../../../src/lib/task-mutations';

vi.mock('../../../src/lib/api', () => ({
  client: { completeTask: vi.fn(), uncompleteTask: vi.fn(), patchTask: vi.fn() },
}));

const task = { id: 'a', status: 'doing', completedAt: null, priority: 3, pinned: false } as Task;
const done = {
  ...task,
  status: 'done',
  completedAt: '2026-12-01T00:00:00Z',
  completionId: 'c1',
} as Task;

describe('mobile task writes', () => {
  afterEach(() => vi.clearAllMocks());

  it('shows completion before the response and restores the original status on failure', async () => {
    const update = vi.fn();
    const refresh = vi.fn();
    const unsubscribe = subscribeTaskMutations(refresh);
    vi.mocked(client.completeTask).mockRejectedValueOnce(new Error('offline'));
    const result = toggleComplete(task, update);
    expect(update).toHaveBeenLastCalledWith(
      expect.objectContaining({ status: 'done', completedAt: expect.any(String) }),
    );
    expect(await result).toBe(false);
    expect(update).toHaveBeenLastCalledWith(task);
    expect(refresh).not.toHaveBeenCalled();
    unsubscribe();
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
  });

  it('offers undo while the request is pending and updates a newly opened view on rollback', async () => {
    const messages: ToastItem[] = [];
    const unbind = bindToastHost({ show: (item) => messages.push(item), clear: vi.fn() });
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
    unbind();
  });

  it('uses the undo token for a recurring task even when the server moves it forward', async () => {
    const messages: ToastItem[] = [];
    const unbind = bindToastHost({ show: (item) => messages.push(item), clear: vi.fn() });
    const next = { ...task, status: 'todo', dueAt: '2026-12-02T00:00:00Z' } as Task;
    vi.mocked(client.completeTask).mockResolvedValueOnce({
      task: next,
      undo: { completionId: 'repeat' },
    });
    vi.mocked(client.uncompleteTask).mockResolvedValueOnce(task);
    const update = vi.fn();
    await toggleComplete(task, update);
    expect(update).toHaveBeenLastCalledWith(next);
    messages[0]?.action?.onPress();
    expect(client.uncompleteTask).toHaveBeenCalledWith('a', { completionId: 'repeat' });
    await vi.waitFor(() => expect(update).toHaveBeenLastCalledWith(task));
    unbind();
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

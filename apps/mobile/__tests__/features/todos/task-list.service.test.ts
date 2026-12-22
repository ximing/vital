import { has, register, resolve } from '@rabjs/react';
import { ApiError } from '@vital/api-client';
import type { Task, TodayDashboard } from '@vital/dto';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { bindToastHost, type ToastItem } from '../../../src/components/toast';
import { TodayService } from '../../../src/features/today/today.service';
import { taskListGroups } from '../../../src/features/todos/list-meta';
import { TaskListService } from '../../../src/features/todos/task-list.service';
import { client } from '../../../src/lib/api';
import { isOpenToday, localDateStamp } from '../../../src/lib/format';
import { AuthService } from '../../../src/services/auth.service';

vi.mock('react-native', () => ({
  AppState: { addEventListener: () => ({ remove: () => undefined }) },
}));
vi.mock('../../../src/lib/api', () => ({
  client: { completeTask: vi.fn(), uncompleteTask: vi.fn() },
}));
vi.mock('../../../src/lib/sync', () => ({
  subscribeSnapshot: () => () => undefined,
  subscribeSync: () => () => undefined,
}));
vi.mock('../../../src/services/auth.service', async () => {
  const { Service } = await import('@rabjs/react');
  return {
    AuthService: class extends Service {
      user = null;
    },
  };
});

const task = { id: 'a', title: '整理笔记', status: 'doing', completedAt: null } as Task;
const done = { ...task, status: 'done', completedAt: new Date().toISOString() } as Task;

describe('task list completion', () => {
  let list: TaskListService;
  let feedback: ToastItem | undefined;

  beforeEach(() => {
    if (!has(AuthService)) register(AuthService);
    if (!has(TaskListService)) register(TaskListService);
    list = resolve(TaskListService);
    list.attach('smart:today', true);
    list.items = [task];
    const unbind = bindToastHost({
      show: (item) => {
        feedback = item;
      },
      clear: () => {
        feedback = undefined;
      },
    });
    return () => {
      list.stop();
      unbind();
    };
  });

  it('updates an existing row before the network responds even without a sync subscription', async () => {
    vi.mocked(client.completeTask).mockRejectedValueOnce(new Error('offline'));
    const result = list.toggleTask(task);
    expect(list.items[0]?.status).toBe('done');
    expect(list.doneOpen).toBe(false);
    expect(await result).toBe(false);
    expect(list.items).toEqual([task]);
    expect(feedback?.tone).toBe('error');
  });

  it.each(['today', 'todos'])(
    'hides a task in both open lists on a %s tap and restores it on server error',
    async (source) => {
      if (!has(TodayService)) register(TodayService);
      const today = resolve(TodayService);
      const row = {
        ...task,
        dueAt: new Date().toISOString(),
        timezone: 'UTC',
        deletedAt: null,
        habitId: null,
      };
      list.items = [row];
      today.dashboard = { tasks: [row] } as TodayDashboard;
      list.start();
      today.start();
      const openToday = () =>
        today.dashboard?.tasks.filter((item) =>
          isOpenToday(item, list.tz, localDateStamp(list.tz)),
        );
      const groups = () =>
        taskListGroups(list.items, list.listId, list.scope, list.taskSort, list.tz, true);
      try {
        vi.mocked(client.completeTask).mockRejectedValueOnce(
          new ApiError(500, 'INTERNAL', 'error'),
        );
        const result = source === 'today' ? today.completeTask(row) : list.toggleTask(row);
        expect(openToday()).toEqual([]);
        expect(groups().restNested).toEqual([]);
        expect(groups().doneCount).toBe(1);

        expect(await result).toBe(false);
        expect(openToday()).toEqual([row]);
        expect(groups().restNested).toEqual([{ task: row, children: [] }]);
        expect(groups().doneCount).toBe(0);
        expect(feedback?.tone).toBe('error');
      } finally {
        today.stop();
      }
    },
  );

  it('restores a row omitted by a refresh on undo, without duplicating it on confirmation', async () => {
    list.start();
    vi.mocked(client.completeTask).mockResolvedValueOnce({
      task: done,
      undo: { completionId: 'c1' },
    });
    const reopened = { ...task, status: 'todo' } as Task;
    vi.mocked(client.uncompleteTask).mockResolvedValueOnce(reopened);
    await list.toggleTask(task);
    expect(list.items).toHaveLength(1);
    list.items = [];
    feedback?.action?.onPress();
    expect(list.items[0]?.status).toBe('todo');
    await vi.waitFor(() => expect(feedback?.tone).toBe('success'));
    expect(list.items).toEqual([reopened]);
  });

  it('does not insert the previous task into a different list on rollback', async () => {
    list.start();
    vi.mocked(client.completeTask).mockRejectedValueOnce(new Error('offline'));
    const result = list.toggleTask(task);
    list.attach('smart:someday', true);
    list.items = [];
    expect(await result).toBe(false);
    expect(list.items).toEqual([]);
  });
});

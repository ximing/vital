import type { QueryClient } from '@tanstack/react-query';
import type { CalendarInstance, Habit, OutcomeDetail, Task, TodayDashboard } from '@vital/dto';
import { TaskWrites } from '@vital/view-model';
import { todayKeys } from '@/features/today/query-keys';
import { todoKeys } from './query-keys';

const queues = new WeakMap<QueryClient, TaskWrites>();
const threads = ['today', 'thread'] as const;

export function cachedTask(qc: QueryClient, id: string): Task | undefined {
  for (const [, data] of qc.getQueriesData<Task[]>({ queryKey: todoKeys.tasksRoot })) {
    const found = data?.find((row) => row.id === id);
    if (found) return found;
  }
  for (const [, data] of qc.getQueriesData<OutcomeDetail>({ queryKey: threads })) {
    const found = data?.tasks.find((row) => row.id === id);
    if (found) return found;
  }
  return (
    qc.getQueryData<TodayDashboard>(todayKeys.dashboard)?.tasks.find((row) => row.id === id) ??
    qc.getQueryData<Task>(todoKeys.item(id))
  );
}

function publish(qc: QueryClient, task: Task) {
  // Cancel stale reads before writing a preview or a confirmed row. Leave initial loads alone.
  const cancel = (queryKey: readonly unknown[]) => {
    void qc.cancelQueries({ queryKey, predicate: (q) => q.state.data !== undefined });
  };
  cancel(todoKeys.tasksRoot);
  cancel(todoKeys.item(task.id));
  cancel(todoKeys.calendarRoot);
  cancel(todayKeys.dashboard);
  cancel(threads);

  const replace = (rows: Task[] | undefined) =>
    rows?.some((row) => row.id === task.id)
      ? rows.map((row) => (row.id === task.id ? task : row))
      : undefined;
  qc.setQueriesData<Task[]>({ queryKey: todoKeys.tasksRoot }, replace);
  qc.setQueryData(todoKeys.item(task.id), task);
  const replaceTasks = <T extends { tasks: Task[] }>(data: T | undefined) => {
    const tasks = replace(data?.tasks);
    return data && tasks ? { ...data, tasks } : undefined;
  };
  qc.setQueryData<TodayDashboard>(todayKeys.dashboard, replaceTasks);
  qc.setQueriesData<OutcomeDetail>({ queryKey: threads }, replaceTasks);
  qc.setQueriesData<CalendarInstance[]>({ queryKey: todoKeys.calendarRoot }, (rows) =>
    rows?.some((row) => row.taskId === task.id)
      ? rows.map((row) =>
          row.taskId === task.id
            ? {
                ...row,
                status: task.status,
                title: task.title,
                priority: task.priority,
                pinned: task.pinned,
              }
            : row,
        )
      : undefined,
  );
}

export function taskWrites(qc: QueryClient): TaskWrites {
  let queue = queues.get(qc);
  if (!queue) {
    queue = new TaskWrites((task) => publish(qc, task));
    queues.set(qc, queue);
  }
  return queue;
}

export function refreshTasks(qc: QueryClient): void {
  if (taskWrites(qc).busy) return;
  void qc.invalidateQueries({ queryKey: todoKeys.all });
  void qc.invalidateQueries({ queryKey: todayKeys.dashboard });
  void qc.invalidateQueries({ queryKey: threads });
  void qc.invalidateQueries({ queryKey: todayKeys.habits });
}

export function adjustHabit(qc: QueryClient, habitId: string, delta: number): void {
  void qc.cancelQueries({ queryKey: todayKeys.habits, exact: true });
  qc.setQueryData<Habit[]>(todayKeys.habits, (rows) =>
    rows?.map((row) =>
      row.id === habitId ? { ...row, todayDone: Math.max(0, row.todayDone + delta) } : row,
    ),
  );
}

// Smart lists omit completed rows after refetch. Remember only this task's
// positions so a later undo can put it back before uncomplete returns.
export function rememberLists(qc: QueryClient, id: string) {
  const positions = qc
    .getQueriesData<Task[]>({ queryKey: todoKeys.tasksRoot })
    .map(([key, tasks]) => ({ key, index: tasks?.findIndex((task) => task.id === id) ?? -1 }))
    .filter(({ index }) => index >= 0);
  return (task: Task) => {
    for (const { key, index } of positions) {
      qc.setQueryData<Task[]>(key, (rows) => {
        if (!rows || rows.some((row) => row.id === id)) return undefined;
        return [...rows.slice(0, index), task, ...rows.slice(index)];
      });
    }
  };
}

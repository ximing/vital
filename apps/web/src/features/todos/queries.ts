import type {
  CalendarInstance,
  Habit,
  CreateListInput,
  CreateTaskFromTextInput,
  CreateTaskInput,
  List,
  PatchListInput,
  PatchTaskInput,
  ReorderListsInput,
  Tag,
  Task,
  TaskPriority,
} from '@vital/dto';
import { completedTaskPatch, taskPatch } from '@vital/view-model';
import { humanError } from '@/lib/errors';
import { adjustHabit, cachedTask, refreshTasks, rememberLists, taskWrites } from './task-writes';
import { useService } from '@rabjs/react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { client } from '@/api/client';
import { markOnboarding } from '@/features/onboarding/mark';
import { TODAY_HOME_STALE_MS } from '@/features/today/query-keys';
import { fetchAllPages } from '@/lib/fetch-all-pages';
import { overdueDueAtForToday, todayYmd } from './model';
import { todoKeys } from './query-keys';
import { TodosUiService } from './todos-ui.service';

export { todoKeys } from './query-keys';

type TaskScope = 'afterToday' | 'completedToday';
export function useListsQuery() {
  return useQuery({
    queryKey: todoKeys.lists,
    queryFn: async (): Promise<List[]> => {
      const res = await client.listLists();
      return res.items;
    },
    staleTime: TODAY_HOME_STALE_MS,
  });
}

export function useTagsQuery() {
  return useQuery({
    queryKey: todoKeys.tags,
    queryFn: async (): Promise<Tag[]> => {
      const res = await client.listTags();
      return res.items;
    },
  });
}

export function useCountsQuery() {
  return useQuery({
    queryKey: todoKeys.counts,
    queryFn: async (): Promise<Record<string, number>> => {
      const res = await client.taskCounts();
      return res.counts;
    },
    refetchInterval: 60_000,
  });
}

export function useTasksQuery(listId: string, enabled = true, scope?: TaskScope) {
  const qc = useQueryClient();
  return useQuery({
    queryKey: scope ? todoKeys.scoped(listId, scope) : todoKeys.tasks(listId),
    queryFn: async ({ signal }) => {
      const items = await fetchAllPages(
        (cursor) => client.listTasks({ listId, cursor, limit: 100, scope }),
        { signal },
      );
      return items.map((task) => taskWrites(qc).current(task));
    },
    select: (tasks) =>
      tasks.filter(
        (task) => !task.deletedAt && (listId !== 'smart:done' || task.status === 'done'),
      ),
    enabled: enabled && listId !== '',
  });
}

export { cachedTask as findTaskInCache, taskWrites };

export function useTaskQuery(id: string | null, enabled = true) {
  const qc = useQueryClient();
  return useQuery({
    queryKey: todoKeys.item(id ?? ''),
    queryFn: () => {
      if (id === null || id === '') throw new Error('task id required');
      return client.getTask(id).then((task) => taskWrites(qc).current(task));
    },
    enabled: enabled && id !== null && id !== '',
  });
}

/** Parent row for the detail back link. List caches count so the title can show before getTask returns. */
export function useParentTask(parentId: string | null): Task | undefined {
  const qc = useQueryClient();
  const query = useQuery({
    queryKey: todoKeys.item(parentId ?? ''),
    queryFn: () => {
      if (parentId === null || parentId === '') throw new Error('parent id required');
      return client.getTask(parentId).then((task) => taskWrites(qc).current(task));
    },
    enabled: parentId !== null && parentId !== '',
    placeholderData: () => (parentId ? cachedTask(qc, parentId) : undefined),
  });
  return parentId ? query.data : undefined;
}

/**
 * Task shown in the detail pane. Subtasks often live on the parent list but
 * not on the current smart list (e.g. today), so the pane must not depend on
 * the visible row set alone.
 */
export function useDetailTask(selectedId: string | null, localTasks: Task[]): Task | undefined {
  const qc = useQueryClient();
  const fromLocal = selectedId ? localTasks.find((task) => task.id === selectedId) : undefined;
  const fromCache =
    selectedId !== null && fromLocal === undefined ? cachedTask(qc, selectedId) : undefined;
  const fetchId = fromLocal === undefined ? selectedId : null;
  const fetched = useTaskQuery(fetchId, fromCache === undefined);
  return fromLocal ?? fromCache ?? fetched.data;
}

export function useCalendarQuery(from: string, to: string, enabled = true) {
  return useQuery({
    queryKey: todoKeys.calendar(from, to),
    queryFn: async (): Promise<CalendarInstance[]> => {
      const res = await client.calendar({ from, to });
      return res.instances;
    },
    enabled,
  });
}

export function useTodoActions() {
  const qc = useQueryClient();
  const todos = useService(TodosUiService);
  const invalidate = () => qc.invalidateQueries({ queryKey: todoKeys.all });

  const create = useMutation({
    mutationFn: (input: CreateTaskInput) => client.createTask(input),
    onSuccess: async (task) => {
      qc.setQueryData(todoKeys.item(task.id), task);
      todos.noteSimilarOpen(task.similarOpenTasks);
      await invalidate();
      await markOnboarding({ createdTask: true });
      // Detail follows selectedId. A subtask is created from its parent pane;
      // selecting the child would replace that pane.
      if (task.parentId === null) todos.setSelected(task.id);
    },
  });

  const createFromText = useMutation({
    mutationFn: (input: CreateTaskFromTextInput) => client.createTaskFromText(input),
    onSuccess: async (task) => {
      qc.setQueryData(todoKeys.item(task.id), task);
      todos.noteSimilarOpen(task.similarOpenTasks);
      await invalidate();
      await markOnboarding({ createdTask: true });
      todos.setSelected(task.id);
      todos.openDetail(task.id);
    },
  });

  const writes = taskWrites(qc);
  const onError = (error: unknown) => todos.showActionError(humanError(error));
  const patch = useMutation({
    networkMode: 'always',
    mutationFn: ({ id, input }: { id: string; input: PatchTaskInput }) => {
      const task = cachedTask(qc, id);
      const save = () => client.patchTask(id, input);
      return task ? writes.write(task, taskPatch(input), save) : save();
    },
    onError,
    onSettled: () => refreshTasks(qc),
  });

  const remove = useMutation({
    networkMode: 'always',
    mutationFn: async (id: string) => {
      const task = cachedTask(qc, id);
      if (!task) return client.deleteTask(id);
      const deletedAt = new Date().toISOString();
      await writes.write(task, { deletedAt }, async (row) => {
        await client.deleteTask(id);
        return { ...row, deletedAt };
      });
    },
    onSuccess: (_, id) => {
      if (todos.selectedId === id) todos.closeDetail();
    },
    onError,
    onSettled: () => refreshTasks(qc),
  });

  const reorder = useMutation({
    mutationFn: (input: { listId: string; parentId?: string | null; orderedIds: string[] }) =>
      client.reorderTasks(input),
    onSuccess: () => invalidate(),
  });

  const createList = useMutation({
    mutationFn: (input: CreateListInput) => client.createList(input),
    onSuccess: () => invalidate(),
  });

  const patchList = useMutation({
    mutationFn: ({ id, input }: { id: string; input: PatchListInput }) =>
      client.patchList(id, input),
    onSuccess: () => invalidate(),
  });

  const deleteList = useMutation({
    mutationFn: (id: string) => client.deleteList(id),
    onSuccess: () => invalidate(),
  });

  const reorderLists = useMutation({
    mutationFn: (input: ReorderListsInput) => client.reorderLists(input),
    onSuccess: () => invalidate(),
  });

  const createTag = useMutation({
    mutationFn: (name: string) => client.createTag({ name }),
    onSuccess: () => invalidate(),
  });

  async function checkIn(habit: Habit): Promise<void> {
    adjustHabit(qc, habit.id, 1);
    try {
      await client.tickHabit(habit.id);
    } catch (err) {
      adjustHabit(qc, habit.id, -1);
      onError(err);
    } finally {
      refreshTasks(qc);
    }
  }

  async function reopen(task: Task, undoId?: () => string | undefined): Promise<void> {
    if (task.habitId) adjustHabit(qc, task.habitId, -1);
    try {
      await writes.write(task, taskPatch({ status: 'todo' }), async (confirmed) => {
        const completionId = undoId?.() ?? confirmed.completionId;
        if (completionId) return client.uncompleteTask(task.id, { completionId });
        if (confirmed.status !== 'done') return confirmed;
        return client.patchTask(task.id, { status: 'todo' });
      });
    } catch (err) {
      if (task.habitId) adjustHabit(qc, task.habitId, 1);
      onError(err);
    } finally {
      refreshTasks(qc);
    }
  }

  async function complete(task: Task): Promise<void> {
    if (task.status === 'canceled') return;
    if (todos.completeUndo?.taskId === task.id) return undoComplete();
    if (task.status === 'done') return reopen(task);
    const restore = rememberLists(qc, task.id);
    let completionId: string | undefined;
    let saved = task;
    const undo = () => {
      const current = qc.getQueryData<Task>(todoKeys.item(task.id)) ?? saved;
      restore(current);
      return reopen(current, () => completionId);
    };
    const sequence = todos.startComplete(task, undo);
    if (task.habitId) adjustHabit(qc, task.habitId, 1);
    try {
      saved = await writes.write(task, completedTaskPatch(), async () => {
        const res = await client.completeTask(task.id);
        completionId = res.undo.completionId;
        return res.task.status === 'done' ? { ...res.task, completionId } : res.task;
      });
      void markOnboarding({ completedTask: true });
    } catch (err) {
      if (todos.completeUndo?.sequence === sequence) todos.dismissUndo();
      if (task.habitId) adjustHabit(qc, task.habitId, -1);
      onError(err);
    } finally {
      refreshTasks(qc);
    }
  }

  async function undoComplete(): Promise<void> {
    const live = todos.completeUndo;
    if (!live) return;
    todos.dismissUndo();
    await live.undo();
  }

  function postponeOverdue(tasks: Task[], timeZone: string): void {
    const today = todayYmd(timeZone);
    for (const task of tasks) {
      const dueAt = overdueDueAtForToday(task, today, timeZone);
      if (dueAt !== null) patch.mutate({ id: task.id, input: { dueAt } });
    }
  }

  function setPriority(task: Task, priority: TaskPriority): void {
    if (task.priority === priority) return;
    patch.mutate({ id: task.id, input: { priority } });
  }

  async function setStatus(task: Task, status: 'todo' | 'doing'): Promise<void> {
    if (task.status === status) return;
    if (task.status === 'done') {
      const opening = todos.completeUndo?.taskId === task.id ? undoComplete() : reopen(task);
      if (status === 'todo') return opening;
      // Show the destination column while uncomplete is obtaining the server row.
      await writes
        .write(task, { status }, async (row) => {
          if (row.status === 'done') return row;
          return client.patchTask(row.id, { status });
        })
        .catch(onError);
      refreshTasks(qc);
      return;
    }
    patch.mutate({ id: task.id, input: { status } });
  }

  return {
    create,
    createFromText,
    patch,
    remove,
    reorder,
    createList,
    patchList,
    deleteList,
    reorderLists,
    createTag,
    complete,
    checkIn,
    undoComplete,
    postponeOverdue,
    setPriority,
    setStatus,
    invalidate,
  };
}

import { raw, Service } from '@rabjs/react';
import { mergeTasksIntoList } from '@vital/api-client';
import type { CalendarInstance, List, ListId, Tag, Task } from '@vital/dto';
import { client } from '../../lib/api';
import { toast } from '../../components/toast';
import { humanError, isNetworkError } from '../../lib/errors';
import {
  DEFAULT_TASK_SORT,
  MANUAL_TASK_SORT,
  defaultTaskSortDir,
  completedOnLocalDay,
  localDateStamp,
  zonedLocalMidnightIso,
  type TaskSort,
  type TaskSortDir,
  type TaskSortKey,
} from '../../lib/format';
import { addDaysYmd, weekDays } from '../../lib/calendar-grid';
import { pullSync, subscribeSnapshot, subscribeSync } from '../../lib/sync';
import { patchTask, subscribeTaskChanges, taskWrites } from '../../lib/task-mutations';
import { AuthService } from '../../services/auth.service';
import { toggleComplete } from './complete';
import { type TaskListView } from './list-meta';

export class TaskListService extends Service {
  listId: ListId = 'smart:today';
  createFromInbox = false;
  items: Task[] = [];
  lists: List[] = [];
  tags: Tag[] = [];
  cursor: string | null = null;
  error: string | null = null;
  offline = false;
  loading = true;
  refreshing = false;
  inboxCreateId: string | undefined = undefined;
  innerView: TaskListView = 'list';
  weekAnchor = '';
  selectedDay = '';
  instances: CalendarInstance[] = [];
  primed = false;
  doneOpen = false;
  scope: 'open' | 'done' = 'open';
  taskSort: TaskSort = DEFAULT_TASK_SORT;
  contextTask: Task | null = null;
  movingTask: Task | null = null;

  private unsubChanges: (() => void) | null = null;
  private revision = 0;
  private unsubSync: (() => void) | null = null;
  private unsubSnapshot: (() => void) | null = null;

  get auth(): AuthService {
    return this.resolve(AuthService);
  }

  get tz(): string {
    return this.auth.user?.timezone ?? 'UTC';
  }

  get weekStartsOn(): 0 | 1 {
    return this.auth.user?.weekStartsOn === 0 ? 0 : 1;
  }

  attach(listId: ListId, createFromInbox: boolean): void {
    const listChanged = listId !== this.listId;
    this.listId = listId;
    this.createFromInbox = createFromInbox;
    if (listChanged) {
      this.scope = 'open';
      this.doneOpen = false;
    }
    if (this.weekAnchor === '') {
      const today = localDateStamp(this.tz);
      this.weekAnchor = today;
      this.selectedDay = today;
    }
    if (listChanged && this.primed) {
      void this.load(false);
    }
  }

  start(): void {
    if (this.unsubSync) return;
    this.unsubChanges = subscribeTaskChanges((task) => this.applyTask(task));
    this.unsubSync = subscribeSync((changes) => {
      if (changes.tasks.length === 0) return;
      if (String(this.listId).startsWith('smart:')) {
        void this.load(false);
      } else {
        this.items = mergeTasksIntoList(this.items, changes.tasks, this.listId).map((row) =>
          taskWrites.current(row),
        );
      }
    });
    this.unsubSnapshot = subscribeSnapshot((reason) => {
      if (reason === 'day') {
        const today = localDateStamp(this.tz);
        this.weekAnchor = today;
        this.selectedDay = today;
      }
      if (reason === 'periodic' && !String(this.listId).startsWith('smart:')) return;
      void this.load(false);
    });
  }

  stop(): void {
    this.unsubChanges?.();
    this.unsubChanges = null;
    this.unsubSync?.();
    this.unsubSync = null;
    this.unsubSnapshot?.();
    this.unsubSnapshot = null;
  }

  applyTask(next: Task, restoreMissing = false): void {
    const idx = this.items.findIndex((row) => row.id === next.id);
    const current = this.items[idx];
    // The shared subscription and the originating view can receive the same write.
    if (current ? raw(current) === raw(next) : !restoreMissing) return;
    this.revision += 1;
    this.items = current
      ? this.items.map((row, i) => (i === idx ? next : row))
      : [next, ...this.items];
  }

  toggleTask(task: Task): Promise<boolean> {
    const listId = this.listId;
    return toggleComplete(
      task,
      (next) => {
        // A refresh can drop a completed task before the user presses undo.
        if (this.listId === listId) this.applyTask(next, true);
      },
      { user: this.auth.user, refreshUser: (next) => this.auth.refreshUser(next) },
    );
  }

  async load(refresh: boolean): Promise<void> {
    const revision = this.revision;
    const listId = this.listId;
    if (refresh) this.refreshing = true;
    else this.loading = true;
    try {
      const donePromise =
        this.listId === 'smart:today'
          ? client.listTasks({ listId: 'smart:done', limit: 100 }).catch(() => null)
          : Promise.resolve(null);
      const [page, listRes, tagRes, donePage] = await Promise.all([
        client.listTasks({ listId: this.listId }),
        client.listLists(),
        client.listTags(),
        donePromise,
      ]);
      const seen = new Set(page.items.map((task) => task.id));
      const doneToday = (donePage?.items ?? []).filter(
        (task) =>
          task.deletedAt === null &&
          task.status === 'done' &&
          !seen.has(task.id) &&
          completedOnLocalDay(task.completedAt, this.tz),
      );
      if (this.listId !== listId) return;
      if (revision !== this.revision) {
        void this.load(false);
        return;
      }
      this.items = [...page.items, ...doneToday].map((task) => taskWrites.current(task));
      this.lists = listRes.items;
      if (this.createFromInbox)
        this.inboxCreateId = this.lists.find((row) => row.kind === 'inbox')?.id;
      this.tags = tagRes.items;
      this.cursor = page.nextCursor;
      this.error = null;
      this.offline = false;
    } catch (err) {
      this.error = humanError(err);
      this.offline = isNetworkError(err);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  async loadWeek(anchor = this.weekAnchor): Promise<void> {
    const start = weekDays(anchor, this.weekStartsOn)[0] ?? anchor;
    const from = zonedLocalMidnightIso(this.tz, start);
    const to = new Date(
      new Date(zonedLocalMidnightIso(this.tz, addDaysYmd(start, 7))).getTime() - 1,
    ).toISOString();
    try {
      const res = await client.calendar({ from, to });
      this.instances = res.instances;
    } catch {
      this.instances = [];
    }
  }

  async reloadFromFocus(view: TaskListView): Promise<void> {
    const changes = await pullSync().catch(() => null);
    if (!this.primed) {
      this.primed = true;
      await this.load(false);
      if (view === 'week') await this.loadWeek();
      return;
    }
    if (changes && changes.tasks.length > 0 && String(this.listId).startsWith('smart:')) {
      await this.load(false);
    }
    if (view === 'week' && changes && changes.tasks.length > 0) await this.loadWeek();
  }

  async patchContext(task: Task, input: Parameters<typeof client.patchTask>[1]): Promise<void> {
    try {
      await patchTask(task, input, this.unsubChanges ? undefined : (next) => this.applyTask(next));
      if (input.listId || String(this.listId).startsWith('smart:')) void this.load(false);
    } catch (err) {
      toast(humanError(err));
    }
  }

  async removeTask(task: Task): Promise<void> {
    const deletedAt = new Date().toISOString();
    try {
      await taskWrites.write(
        task,
        { deletedAt },
        async (row) => {
          await client.deleteTask(task.id);
          return { ...row, deletedAt };
        },
        this.unsubChanges ? undefined : (next) => this.applyTask(next),
      );
      this.items = this.items.filter((row) => row.id !== task.id);
    } catch (err) {
      toast(humanError(err));
    }
  }

  async loadMore(): Promise<void> {
    if (this.cursor === null) return;
    const page = await client.listTasks({ listId: this.listId, cursor: this.cursor });
    this.items = [...this.items, ...page.items.map((row) => taskWrites.current(row))];
    this.cursor = page.nextCursor;
  }

  prepend(task: Task): void {
    this.items = [task, ...this.items];
  }

  setInnerView(view: TaskListView): void {
    this.innerView = view;
  }

  setSelectedDay(ymd: string): void {
    this.selectedDay = ymd;
  }

  shiftWeek(days: number, today: string): void {
    const next = days === 0 ? today : addDaysYmd(this.weekAnchor, days);
    this.weekAnchor = next;
    this.selectedDay = next;
    void this.loadWeek(next);
  }

  toggleDoneOpen(): void {
    this.doneOpen = !this.doneOpen;
  }

  setScope(scope: 'open' | 'done'): void {
    this.scope = scope;
  }

  setTaskSortKey(key: TaskSortKey): void {
    if (key === 'manual') {
      this.taskSort = MANUAL_TASK_SORT;
      return;
    }
    if (this.taskSort.key === key) return;
    const dir = this.taskSort.key === 'manual' ? defaultTaskSortDir(key) : this.taskSort.dir;
    this.taskSort = { key, dir };
  }

  setTaskSortDir(dir: TaskSortDir): void {
    const key = this.taskSort.key === 'manual' ? 'updated' : this.taskSort.key;
    this.taskSort = { key, dir };
  }

  openContext(task: Task): void {
    this.contextTask = task;
  }

  closeContext(): void {
    this.contextTask = null;
  }

  openMove(task: Task): void {
    this.movingTask = task;
    this.contextTask = null;
  }

  closeMove(): void {
    this.movingTask = null;
  }
}

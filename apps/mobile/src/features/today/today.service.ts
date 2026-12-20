import { AppState, type AppStateStatus } from 'react-native';
import { Service } from '@rabjs/react';
import type {
  AgentActionLogItem,
  AgentExecution,
  CreateHabitInput,
  Habit,
  List,
  Tag,
  Task,
  TodayDashboard,
} from '@vital/dto';
import { toast } from '../../components/toast';
import { client } from '../../lib/api';
import { humanError, isNetworkError } from '../../lib/errors';
import { isOverdue } from '../../lib/format';
import { createCoalescedRunner } from '../../lib/coalesce';
import { pullSync, subscribeSnapshot, subscribeSync } from '../../lib/sync';
import {
  patchTask,
  subscribeTaskChanges,
  subscribeTaskMutations,
  taskWrites,
} from '../../lib/task-mutations';
import { AuthService } from '../../services/auth.service';
import { toggleComplete } from '../todos/complete';
import { habitProgress, habitTodayTask, postponeDueAt } from './model';

const SYNC_DEBOUNCE_MS = 500;
const EXEC_POLL_MS = 15_000;

export class TodayService extends Service {
  dashboard: TodayDashboard | null = null;
  upcomingTasks: Task[] = [];
  habits: Habit[] = [];
  lists: List[] = [];
  tags: Tag[] = [];
  proposals: AgentActionLogItem[] = [];
  executions: AgentExecution[] = [];
  settleBusyId: string | null = null;
  loading = true;
  refreshing = false;
  error: string | null = null;
  offline = false;
  clock = new Date();

  private hasData = false;
  /** An older dashboard refresh must not replace a local task edit or habit check-in. */
  private taskRevision = 0;
  private pendingTicks = 0;
  private unsubChanges: (() => void) | null = null;
  private habitsRevision = 0;
  private readonly runLoad = createCoalescedRunner();
  private unsubSync: (() => void) | null = null;
  private unsubTasks: (() => void) | null = null;
  private unsubSnapshot: (() => void) | null = null;
  private syncTimer: ReturnType<typeof setTimeout> | null = null;
  private execTimer: ReturnType<typeof setInterval> | null = null;
  private appStateSub: { remove: () => void } | null = null;

  get auth(): AuthService {
    return this.resolve(AuthService);
  }

  get activeHabits(): Habit[] {
    return this.habits.filter((habit) => habit.active);
  }

  get inboxId(): string | undefined {
    return this.lists.find((row) => row.kind === 'inbox')?.id;
  }

  get agentRunningCount(): number {
    return this.executions.filter((item) => item.status === 'running').length;
  }

  get agentFailedCount(): number {
    return this.executions.filter((item) => item.status === 'failed').length;
  }

  start(): void {
    if (this.unsubSync) return;
    this.unsubSync = subscribeSync((changes) => {
      if (changes.tasks.length === 0 && changes.inbox.length === 0 && changes.reports.length === 0) {
        return;
      }
      if (this.syncTimer) clearTimeout(this.syncTimer);
      this.syncTimer = setTimeout(() => {
        void this.load(false);
      }, SYNC_DEBOUNCE_MS);
    });
    this.startExecPoll();
    if (!this.unsubSnapshot) {
      this.unsubSnapshot = subscribeSnapshot(() => {
        void this.load(false);
      });
    }
    if (!this.unsubTasks) {
      this.unsubChanges = subscribeTaskChanges((next) => {
        if (this.dashboard?.tasks.some((task) => task.id === next.id)) this.applyTask(next);
      });
      this.unsubTasks = subscribeTaskMutations(() => {
        void this.load(false);
      });
    }
  }

  stop(): void {
    this.unsubSync?.();
    this.unsubSync = null;
    this.unsubSnapshot?.();
    this.unsubSnapshot = null;
    this.unsubChanges?.();
    this.unsubChanges = null;
    this.unsubTasks?.();
    this.unsubTasks = null;
    if (this.syncTimer) {
      clearTimeout(this.syncTimer);
      this.syncTimer = null;
    }
    this.stopExecPoll();
  }

  private startExecPoll(): void {
    if (this.appStateSub) return;
    const tick = async (): Promise<void> => {
      try {
        this.executions = await client.listAgentExecutions(1);
      } catch {
        // Pulse is best-effort.
      }
    };
    const onState = (state: AppStateStatus): void => {
      if (state === 'active') {
        void tick();
        if (this.execTimer === null) this.execTimer = setInterval(() => void tick(), EXEC_POLL_MS);
        return;
      }
      if (this.execTimer) {
        clearInterval(this.execTimer);
        this.execTimer = null;
      }
    };
    onState(AppState.currentState);
    this.appStateSub = AppState.addEventListener('change', onState);
  }

  private stopExecPoll(): void {
    this.appStateSub?.remove();
    this.appStateSub = null;
    if (this.execTimer) {
      clearInterval(this.execTimer);
      this.execTimer = null;
    }
  }

  async load(isRefresh = false): Promise<void> {
    const refresh = isRefresh;
    await this.runLoad(async () => {
      const taskRevision = this.taskRevision;
      const habitsRevision = this.habitsRevision;
      if (refresh) this.refreshing = true;
      else if (!this.hasData) this.loading = true;
      try {
        const [nextDashboard, nextHabits, listRes, tagRes, actions, upcoming] = await Promise.all([
          client.getToday(),
          client.listHabits(),
          client.listLists(),
          client.listTags(),
          client.listAgentActions({ days: 7 }),
          client.listTasks({ listId: 'smart:upcoming', limit: 100 }).catch(() => null),
        ]);
        if (taskRevision === this.taskRevision || !this.dashboard) {
          this.dashboard = {
            ...nextDashboard,
            tasks: nextDashboard.tasks.map((task) => taskWrites.current(task)),
          };
        }
        if (upcoming) this.upcomingTasks = upcoming.items;
        if (!this.pendingTicks && habitsRevision === this.habitsRevision) this.habits = nextHabits;
        this.lists = listRes.items;
        this.tags = tagRes.items;
        this.proposals = actions.filter((item) => item.feedback === 'pending');
        this.hasData = true;
        this.error = null;
        this.offline = false;
        this.clock = new Date();
      } catch (err) {
        this.error = humanError(err);
        this.offline = isNetworkError(err);
      } finally {
        this.loading = false;
        this.refreshing = false;
      }
    });
  }

  async refresh(): Promise<void> {
    await this.load(true);
  }

  async reloadFromFocus(): Promise<void> {
    await pullSync().catch(() => null);
    await this.load(false);
  }

  applyTask(next: Task): void {
    const prev = this.dashboard;
    if (!prev) return;
    this.taskRevision += 1;
    const idx = prev.tasks.findIndex((row) => row.id === next.id);
    const tasks = idx < 0 ? [next, ...prev.tasks] : prev.tasks.map((row, i) => (i === idx ? next : row));
    this.dashboard = { ...prev, tasks };
  }

  private async runAction(work: () => Promise<void>): Promise<void> {
    try {
      await work();
      await this.refresh();
    } catch (err) {
      toast(humanError(err));
    }
  }

  async tickHabit(habit: Habit): Promise<void> {
    if (habitProgress(habit).complete) return;
    const open = habitTodayTask(this.dashboard?.tasks ?? [], habit.id);
    this.pendingTicks += 1;
    try {
      if (open) {
        if (!(await this.completeTask(open))) return;
      } else {
        this.noteHabitTick(habit.id);
        this.replaceHabit(await client.tickHabit(habit.id));
      }
    } catch (err) {
      if (!open) this.noteHabitTick(habit.id, -1);
      toast(humanError(err));
      return;
    } finally {
      this.pendingTicks -= 1;
      this.habitsRevision += 1;
    }
    // Task completion already schedules a background reload through subscribeTaskMutations.
    if (!open || !this.unsubTasks) void this.load(false);
  }

  completeTask(task: Task): Promise<boolean> {
    // The callback also receives the toast undo and any rollback. Count only
    // transitions, so the server acknowledgement cannot tick the ring twice.
    let counted = task.status === 'done';
    return toggleComplete(
      task,
      (next) => {
        const done = next.status === 'done';
        if (task.habitId && done !== counted) this.noteHabitTick(task.habitId, done ? 1 : -1);
        counted = done;
        if (!this.unsubChanges || !this.dashboard?.tasks.some((row) => row.id === next.id)) {
          this.applyTask(next);
        }
      },
      { user: this.auth.user, refreshUser: (next) => this.auth.refreshUser(next) },
    );
  }

  /** Move the lane immediately. A later reload replaces this with the server count. */
  private noteHabitTick(id: string, delta = 1): void {
    this.habitsRevision += 1;
    this.habits = this.habits.map((row) =>
      row.id === id ? { ...row, todayDone: Math.max(0, row.todayDone + delta) } : row,
    );
  }

  private replaceHabit(next: Habit): void {
    this.habitsRevision += 1;
    this.habits = this.habits.map((row) => (row.id === next.id ? next : row));
  }

  async postponeOverdue(): Promise<void> {
    const tz = this.auth.user?.timezone ?? 'UTC';
    const overdue = (this.dashboard?.tasks ?? []).filter((task) => isOverdue(task));
    if (overdue.length === 0) return;
    await this.runAction(async () => {
      await Promise.all(
        overdue.map((task) => {
          const dueAt = postponeDueAt(task, tz);
          if (dueAt === null) return Promise.resolve();
          return patchTask(task, { dueAt }, (next) => this.applyTask(next));
        }),
      );
    });
  }

  async createOutcome(name: string): Promise<void> {
    const trimmed = name.trim();
    if (trimmed === '') return;
    await this.runAction(async () => {
      await client.createOutcome({ name: trimmed });
    });
  }

  async undoOutcome(id: string): Promise<void> {
    await this.runAction(async () => {
      await client.undoOutcome(id);
    });
  }

  async refreshOutcome(id: string): Promise<void> {
    await this.runAction(async () => {
      await client.refreshOutcome(id);
    });
  }

  async closeOutcome(id: string): Promise<void> {
    await this.runAction(async () => {
      await client.closeOutcome(id);
    });
  }

  async reopenOutcome(id: string): Promise<void> {
    await this.runAction(async () => {
      await client.reopenOutcome(id);
    });
  }

  async enableHabit(input: CreateHabitInput): Promise<void> {
    await this.runAction(async () => {
      await client.createHabit(input);
    });
  }

  async settleProposal(id: string, feedback: 'accepted' | 'dismissed'): Promise<void> {
    if (this.settleBusyId !== null) return;
    this.settleBusyId = id;
    try {
      await this.runAction(async () => {
        await client.sendAgentActionFeedback(id, { feedback });
      });
    } finally {
      this.settleBusyId = null;
    }
  }
}

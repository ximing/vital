import { resolve, Service } from '@rabjs/react';
import type { AgentAction, SimilarTaskHit, Task } from '@vital/dto';
import {
  DEFAULT_TASK_SORT,
  MANUAL_TASK_SORT,
  UNDO_COMPLETE_MS,
  defaultTaskSortDir,
  type BoardMode,
  type TaskSort,
  type TaskSortDir,
  type TaskSortKey,
} from './model';

export type DraftJobStatus = 'idle' | 'queued' | 'failed';

export type CompleteUndo = {
  taskId: string;
  title: string;
  sequence: number;
  undo: () => Promise<void>;
};

export class TodosUiService extends Service {
  selectedId: string | null = null;
  detailOpen = false;
  listFilter = '';
  filterFocusNonce = 0;
  quickAddNonce = 0;
  /** Bumps when `s` should open the detail schedule popover. */
  scheduleNonce = 0;
  scheduleHandled = 0;
  moveTaskId: string | null = null;
  pendingDeleteId: string | null = null;
  hideCompleted = true;
  boardMode: BoardMode = 'status';
  taskSort: TaskSort = DEFAULT_TASK_SORT;
  completeUndo: CompleteUndo | null = null;
  get completingIds(): string[] {
    return this.completeUndo ? [this.completeUndo.taskId] : [];
  }

  actionError: string | null = null;
  private errorTimer: ReturnType<typeof setTimeout> | null = null;
  /** Per-task agent draft job, survives closing the detail pane. */
  draftStatus: Record<string, DraftJobStatus> = {};
  draftPolled: Record<string, AgentAction | null> = {};
  draftError: Record<string, string | null> = {};
  /** Non-blocking duplicate hint after a user-facing create/convert. */
  similarOpen: SimilarTaskHit[] = [];
  private sequence = 0;
  private undoTimer: ReturnType<typeof setTimeout> | null = null;

  setSelected(id: string | null): void {
    this.selectedId = id;
  }

  openDetail(id: string): void {
    this.selectedId = id;
    this.detailOpen = true;
  }

  closeDetail(): void {
    this.detailOpen = false;
  }

  setListFilter(q: string): void {
    this.listFilter = q;
  }

  requestFilterFocus(): void {
    this.filterFocusNonce += 1;
  }

  requestQuickAdd(): void {
    this.quickAddNonce += 1;
  }

  requestSchedule(): void {
    this.scheduleNonce += 1;
  }

  /** True once per requestSchedule, including a detail pane that mounts afterwards. */
  takeScheduleOpen(): boolean {
    if (this.scheduleNonce === this.scheduleHandled) return false;
    this.scheduleHandled = this.scheduleNonce;
    return true;
  }

  openMove(id: string): void {
    this.moveTaskId = id;
  }

  closeMove(): void {
    this.moveTaskId = null;
  }

  requestDelete(id: string): void {
    this.pendingDeleteId = id;
  }

  clearDelete(): void {
    this.pendingDeleteId = null;
  }

  setHideCompleted(hide: boolean): void {
    this.hideCompleted = hide;
  }

  setBoardMode(mode: BoardMode): void {
    this.boardMode = mode;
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

  startComplete(task: Task, undo: () => Promise<void>): number {
    this.clearTimer();
    this.sequence += 1;
    this.completeUndo = { taskId: task.id, title: task.title, sequence: this.sequence, undo };
    this.undoTimer = setTimeout(() => this.dismissUndo(), UNDO_COMPLETE_MS);
    return this.sequence;
  }

  showActionError(message: string): void {
    if (this.errorTimer) clearTimeout(this.errorTimer);
    this.actionError = message;
    this.errorTimer = setTimeout(() => {
      this.actionError = null;
      this.errorTimer = null;
    }, UNDO_COMPLETE_MS);
  }

  dismissUndo(): void {
    this.clearTimer();
    this.completeUndo = null;
  }

  draftJobStatus(taskId: string): DraftJobStatus {
    return this.draftStatus[taskId] ?? 'idle';
  }

  draftJobPolled(taskId: string): AgentAction | null {
    return this.draftPolled[taskId] ?? null;
  }

  draftJobError(taskId: string): string | null {
    return this.draftError[taskId] ?? null;
  }

  noteSimilarOpen(hits: SimilarTaskHit[] | undefined): void {
    this.similarOpen = hits && hits.length > 0 ? hits : [];
  }

  dismissSimilarOpen(): void {
    this.similarOpen = [];
  }

  setDraftJob(
    taskId: string,
    patch: { status?: DraftJobStatus; polled?: AgentAction | null; error?: string | null },
  ): void {
    if (patch.status !== undefined)
      this.draftStatus = { ...this.draftStatus, [taskId]: patch.status };
    if (patch.polled !== undefined)
      this.draftPolled = { ...this.draftPolled, [taskId]: patch.polled };
    if (patch.error !== undefined) this.draftError = { ...this.draftError, [taskId]: patch.error };
  }

  reset(): void {
    this.clearTimer();
    this.selectedId = null;
    this.detailOpen = false;
    this.listFilter = '';
    this.filterFocusNonce = 0;
    this.quickAddNonce = 0;
    this.scheduleNonce = 0;
    this.scheduleHandled = 0;
    this.moveTaskId = null;
    this.pendingDeleteId = null;
    this.hideCompleted = true;
    this.boardMode = 'status';
    this.taskSort = DEFAULT_TASK_SORT;
    this.completeUndo = null;
    if (this.errorTimer) clearTimeout(this.errorTimer);
    this.errorTimer = null;
    this.actionError = null;
    this.draftStatus = {};
    this.draftPolled = {};
    this.draftError = {};
    this.similarOpen = [];
  }

  private clearTimer(): void {
    if (this.undoTimer !== null) {
      clearTimeout(this.undoTimer);
      this.undoTimer = null;
    }
  }
}

export function todosUi(): TodosUiService {
  return resolve(TodosUiService);
}

export function resetTodosUi(): void {
  todosUi().reset();
}

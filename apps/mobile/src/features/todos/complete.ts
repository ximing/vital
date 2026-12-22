import type { Task, UserProfile } from '@vital/dto';
import { completedTaskPatch, taskPatch } from '@vital/view-model';
import { client } from '../../lib/api';
import { copy } from '../../lib/copy';
import { toast, UNDO_MS, type ToastItem } from '../../components/toast';
import { humanError, isNetworkError } from '../../lib/errors';
import { markOnboarding } from '../../lib/onboarding';
import { notifyTaskMutation, taskWrites } from '../../lib/task-mutations';

function showFailure(message: string, task: Task, err: unknown) {
  const reason = isNetworkError(err) ? copy.toast.networkError : humanError(err);
  toast({ tone: 'error', message, detail: `${task.title} · ${reason}`, durationMs: 5000 });
}

async function reopen(
  task: Task,
  onTask: (next: Task) => void,
  undo?: { original: Task; completionId: () => string | undefined },
): Promise<boolean> {
  const pending: ToastItem = { tone: 'pending', message: copy.toast.reopening, detail: task.title };
  toast(pending);
  try {
    // A repeating task may already point to tomorrow when undo is pressed.
    const original = undo?.original;
    const changes = taskPatch({ status: 'todo' });
    if (original && (original.recurrence || original.recurrenceKind)) {
      changes.dueAt = original.dueAt;
      changes.startAt = original.startAt;
      changes.reminderAt = original.reminderAt;
    }
    await taskWrites.write(
      task,
      changes,
      async (confirmed) => {
        const completionId = undo?.completionId() ?? confirmed.completionId;
        if (completionId) return client.uncompleteTask(task.id, { completionId });
        // Older thread/subtask payloads can lack a completion id. If completion
        // itself failed, a queued undo has nothing left to do.
        if (confirmed.status !== 'done') return confirmed;
        return client.patchTask(task.id, { status: 'todo' });
      },
      onTask,
    );
    toast.replace(pending, { tone: 'success', message: copy.toast.reopened, detail: task.title });
    notifyTaskMutation();
    return true;
  } catch (err) {
    showFailure(copy.toast.reopenFailed, task, err);
    return false;
  }
}

export async function toggleComplete(
  task: Task,
  onTask: (next: Task) => void,
  onboarding?: { user: UserProfile | null; refreshUser: (next: UserProfile) => void },
): Promise<boolean> {
  if (task.status === 'canceled') return false;
  if (task.status === 'done') return reopen(task, onTask);
  // A second press can reach the old open row before React removes it.
  if (taskWrites.current(task).status === 'done') return false;
  let undoId: string | undefined;
  let saved = task;
  try {
    const write = taskWrites.write(
      task,
      completedTaskPatch(),
      async () => {
        const res = await client.completeTask(task.id);
        undoId = res.undo.completionId;
        saved = res.task.status === 'done' ? { ...res.task, completionId: undoId } : res.task;
        return saved;
      },
      onTask,
    );
    const pending: ToastItem = {
      tone: 'pending',
      message: copy.toast.completing,
      detail: task.title,
      action: {
        label: copy.actions.undo,
        onPress: () => {
          void reopen(saved, onTask, { original: task, completionId: () => undoId });
        },
      },
    };
    toast(pending);
    const confirmed = await write;
    toast.replace(pending, {
      ...pending,
      tone: 'success',
      message: confirmed.status === 'done' ? copy.actions.completed : copy.toast.completedOnce,
      durationMs: UNDO_MS,
    });
    notifyTaskMutation();
    if (onboarding) {
      void markOnboarding(onboarding.user, onboarding.refreshUser, { completedTask: true });
    }
    return true;
  } catch (err) {
    showFailure(copy.toast.completeFailed, task, err);
    return false;
  }
}

import type { Task, UserProfile } from '@vital/dto';
import { completedTaskPatch, taskPatch } from '@vital/view-model';
import { client } from '../../lib/api';
import { copy } from '../../lib/copy';
import { toast, UNDO_MS } from '../../components/toast';
import { humanError } from '../../lib/errors';
import { markOnboarding } from '../../lib/onboarding';
import { notifyTaskMutation, taskWrites } from '../../lib/task-mutations';

let undoTaskId: string | null = null;

async function reopen(
  task: Task,
  onTask: (next: Task) => void,
  undoId?: () => string | undefined,
): Promise<boolean> {
  try {
    await taskWrites.write(
      task,
      taskPatch({ status: 'todo' }),
      async (confirmed) => {
        const completionId = undoId?.() ?? confirmed.completionId;
        if (completionId) return client.uncompleteTask(task.id, { completionId });
        // Older thread/subtask payloads can lack a completion id. If completion
        // itself failed, a queued undo has nothing left to do.
        if (confirmed.status !== 'done') return confirmed;
        return client.patchTask(task.id, { status: 'todo' });
      },
      onTask,
    );
    notifyTaskMutation();
    return true;
  } catch (err) {
    toast(humanError(err));
    return false;
  }
}

export async function toggleComplete(
  task: Task,
  onTask: (next: Task) => void,
  onboarding?: { user: UserProfile | null; refreshUser: (next: UserProfile) => void },
): Promise<boolean> {
  if (task.status === 'canceled') return false;
  if (task.status === 'done') {
    if (undoTaskId === task.id) {
      toast.clear();
      undoTaskId = null;
    }
    return reopen(task, onTask);
  }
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
    undoTaskId = task.id;
    toast({
      message: copy.actions.completed,
      durationMs: UNDO_MS,
      action: {
        label: copy.actions.undo,
        onPress: () => {
          undoTaskId = null;
          void reopen(saved, onTask, () => undoId);
        },
      },
    });
    await write;
    notifyTaskMutation();
    if (onboarding) {
      void markOnboarding(onboarding.user, onboarding.refreshUser, { completedTask: true });
    }
    return true;
  } catch (err) {
    toast(humanError(err));
    return false;
  }
}

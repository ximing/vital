import type { PatchTaskInput, Task } from '@vital/dto';
import { TaskWrites, taskPatch } from '@vital/view-model';
import { client } from './api';

type Listener = () => void;
const listeners = new Set<Listener>();

/** Today and other day-scoped screens refetch after a task is completed or undone. */
export function subscribeTaskMutations(listener: Listener): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

export function notifyTaskMutation(): void {
  for (const listener of listeners) listener();
}

const updates = new Set<(task: Task) => void>();

/** Local previews and rollbacks must not trigger network reloads. */
export function subscribeTaskChanges(listener: (task: Task) => void): () => void {
  updates.add(listener);
  return () => {
    updates.delete(listener);
  };
}

export const taskWrites = new TaskWrites((task) => {
  for (const update of updates) update(task);
});

export function patchTask(task: Task, input: PatchTaskInput, update?: (next: Task) => void) {
  return taskWrites.write(task, taskPatch(input), () => client.patchTask(task.id, input), update);
}

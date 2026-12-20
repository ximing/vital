import type { PatchTaskInput, Task } from '@vital/dto';

type Listener = (task: Task) => void;
type Pending = {
  confirmed: Task;
  changes: Partial<Task>[];
  listeners: Set<Listener>;
  tail?: Promise<void>;
};

/** Only project fields carried by the DTO. The server resolves dueYmd in the user's zone. */
export function taskPatch(input: PatchTaskInput): Partial<Task> {
  const changes = Object.fromEntries(
    Object.entries(input).filter(([key, value]) => key !== 'dueYmd' && value !== undefined),
  );
  if (input.notes === null) changes.notes = '';
  if (input.status !== undefined) {
    changes.completedAt = null;
    changes.completionId = null;
  }
  return changes;
}

export function completedTaskPatch(): Partial<Task> {
  return { status: 'done', completedAt: new Date().toISOString(), completionId: null };
}

/**
 * Publish every edit immediately, but send writes to the same task in order.
 * On settlement replay later edits over the last confirmed row. This also lets
 * a quick undo use the completion id returned by the preceding request.
 */
export class TaskWrites {
  private pending = new Map<string, Pending>();

  constructor(private readonly publish: Listener) {}

  get busy(): boolean {
    return this.pending.size > 0;
  }

  /** A view opened mid-write can follow the pending row through settlement. */
  current(task: Task, listener?: Listener): Task {
    const row = this.pending.get(task.id);
    if (!row) return task;
    if (listener) row.listeners.add(listener);
    const current = { ...row.confirmed };
    for (const change of row.changes) Object.assign(current, change);
    return current;
  }

  write(
    task: Task,
    changes: Partial<Task>,
    send: (confirmed: Task) => Promise<Task>,
    listener?: Listener,
  ): Promise<Task> {
    const row: Pending = this.pending.get(task.id) ?? {
      confirmed: task,
      changes: [],
      listeners: new Set(),
    };
    this.pending.set(task.id, row);
    row.changes.push(changes);
    if (listener) row.listeners.add(listener);
    const emit = () => {
      const next = this.current(row.confirmed);
      this.publish(next);
      for (const update of row.listeners) update(next);
    };
    const commit = async () => {
      try {
        row.confirmed = await send(row.confirmed);
        return row.confirmed;
      } finally {
        row.changes.shift();
        if (!row.changes.length) this.pending.delete(task.id);
        emit();
      }
    };
    emit();
    const result = row.tail ? row.tail.then(commit) : commit();
    row.tail = result.then(
      () => undefined,
      () => undefined,
    );
    return result;
  }
}

import { useEffect, useRef, useState } from 'react';
import type { Task } from '@vital/dto';

const CHECK_MS = 260;

/** Keep the check in the tapped row briefly. Writes and undo start immediately. */
export function useTaskCompletionFeedback(tasks: Task[], onToggle: (task: Task) => void) {
  const [held, setHeld] = useState<Task[]>([]);
  const timers = useRef(new Map<string, ReturnType<typeof setTimeout>>());

  useEffect(() => {
    const active = timers.current;
    return () => {
      for (const timer of active.values()) clearTimeout(timer);
      active.clear();
    };
  }, []);

  function toggle(task: Task) {
    if (timers.current.has(task.id)) return;
    if (task.status === 'todo' || task.status === 'doing') {
      setHeld((rows) => [...rows, task]);
      const timer = setTimeout(() => {
        timers.current.delete(task.id);
        setHeld((rows) => rows.filter((row) => row.id !== task.id));
      }, CHECK_MS);
      timers.current.set(task.id, timer);
    }
    onToggle(task);
  }

  // Group and sort by the original row until the check has been visible.
  // A rollback or quick undo takes precedence over the transition.
  const finishing = new Set<string>();
  if (held.length === 0) return { rows: tasks, finishing, toggle };
  const rows = [...tasks];
  for (const before of held) {
    const index = rows.findIndex((row) => row.id === before.id);
    const current = rows[index];
    if (current && current.status !== 'done' && current.dueAt === before.dueAt) continue;
    finishing.add(before.id);
    if (index < 0) rows.push(before);
    else rows[index] = before;
  }

  return { rows, finishing, toggle };
}

import type { Task } from '@vital/dto';
import { describe, expect, it } from 'vitest';
import { taskListGroups } from '../../../src/features/todos/list-meta';
import { DEFAULT_TASK_SORT } from '../../../src/lib/format';

const parent = { id: 'parent', status: 'todo', parentId: null, dueAt: null, pinned: true } as Task;
const child = { ...parent, id: 'child', parentId: parent.id, pinned: false };

function done(task: Task): Task {
  return { ...task, status: 'done', completedAt: new Date().toISOString() };
}

describe('mobile task groups', () => {
  it('moves a completed child out of its pinned parent into the completed section', () => {
    const completed = done(child);
    const rows = [parent, completed];
    const groups = taskListGroups(rows, 'smart:today', 'open', DEFAULT_TASK_SORT, 'UTC', true);
    expect(groups.pinnedRoots).toEqual([{ task: parent, children: [] }]);
    expect(groups.doneRoots).toEqual([{ task: completed, children: [] }]);
    expect(groups.doneCount).toBe(1);
  });

  it('keeps an open child actionable when its parent moves to the done tab', () => {
    const completed = done(parent);
    const rows = [completed, child];
    const open = taskListGroups(rows, 'list', 'open', DEFAULT_TASK_SORT, 'UTC', true);
    const past = taskListGroups(rows, 'list', 'done', DEFAULT_TASK_SORT, 'UTC', true);
    expect(open.restNested).toEqual([{ task: child, children: [] }]);
    expect(open.pinnedRoots).toEqual([]);
    expect(open.doneRoots).toEqual([]);
    expect(past.pinnedRoots).toEqual([{ task: completed, children: [] }]);
    expect(past.restNested).toEqual([]);
  });

  it('counts individual completions and removes reopened tasks from smart:done', () => {
    const rows = [done(parent), done(child)];
    const today = taskListGroups(rows, 'smart:today', 'open', DEFAULT_TASK_SORT, 'UTC', true);
    expect(today.doneRoots).toHaveLength(1);
    expect(today.doneCount).toBe(2);
    const past = taskListGroups(
      [parent, done(child)],
      'smart:done',
      'open',
      DEFAULT_TASK_SORT,
      'UTC',
      true,
    );
    expect(past.pinnedRoots).toEqual([]);
    expect(past.restNested.map(({ task }) => task.id)).toEqual([child.id]);
  });
});

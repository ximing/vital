import { describe, expect, it } from 'vitest';
import type { Task } from '@vital/dto';
import {
  completedOnLocalDay,
  isOpenToday,
  isOverdue,
  localDateStamp,
  nestTasks,
  startOfLocalDayIso,
} from '../../src/lib/format';

function sample(over: Partial<Task> & Pick<Task, 'dueAt' | 'timezone'>): Task {
  return {
    id: '11111111-1111-4111-8111-111111111111',
    listId: '22222222-2222-4222-8222-222222222222',
    parentId: null,
    outcomeId: null,
    estimateMinutes: null,
    deferCount: 0,
    delegable: false,
    habitId: null,
    habitSeq: null,
    title: 't',
    notes: '',
    status: 'todo',
    priority: 2,
    pinned: false,
    startAt: null,
    reminderMode: null,
    reminderOffsetMinutes: null,
    reminderAt: null,
    isAllDay: true,
    recurrence: null,
    recurrenceKind: null,
    recurrenceDtstart: null,
    completedAt: null,
    sortOrder: 0,
    tagIds: [],
    deletedAt: null,
    createdAt: '2026-09-01T00:00:00.000Z',
    updatedAt: '2026-09-01T00:00:00.000Z',
    ...over,
  };
}

describe('nestTasks', () => {
  it('puts the most recently updated task first by default', () => {
    const stale = sample({
      id: 'a',
      dueAt: null,
      timezone: 'UTC',
      updatedAt: '2026-01-01T00:00:00.000Z',
      sortOrder: 1,
    });
    const fresh = sample({
      id: 'b',
      dueAt: null,
      timezone: 'UTC',
      updatedAt: '2026-06-01T00:00:00.000Z',
      sortOrder: 2,
    });
    expect(nestTasks([stale, fresh]).map((row) => row.task.id)).toEqual(['b', 'a']);
    expect(nestTasks([stale, fresh], { key: 'updated', dir: 'asc' }).map((row) => row.task.id)).toEqual([
      'a',
      'b',
    ]);
  });

  it('shows a completed subtask when its parent is not in the set', () => {
    const child = sample({
      id: 'child',
      parentId: 'parent',
      dueAt: null,
      timezone: 'UTC',
      status: 'done',
      completedAt: '2026-09-06T01:00:00.000Z',
    });
    const nodes = nestTasks([child]);
    expect(nodes.map((row) => row.task.id)).toEqual(['child']);
    expect(completedOnLocalDay(child.completedAt, 'Asia/Shanghai', new Date('2026-09-06T00:00:00.000Z'))).toBe(
      true,
    );
    expect(completedOnLocalDay('2026-09-05T10:00:00.000Z', 'Asia/Shanghai', new Date('2026-09-06T00:00:00.000Z'))).toBe(
      false,
    );
  });
});

describe('isOpenToday', () => {
  const timezone = 'Asia/Shanghai';
  const task = sample({ timezone, dueAt: '2026-09-05T16:00:00.000Z', status: 'doing' });
  const visible = (row: Task) => isOpenToday(row, timezone, '2026-09-06');

  it('drops a preview immediately and shows the original row on rollback', () => {
    expect(visible(task)).toBe(true);
    expect(visible({ ...task, status: 'done' })).toBe(false);
    expect(visible({ ...task, status: 'canceled' })).toBe(false);
    expect(visible({ ...task, deletedAt: task.updatedAt })).toBe(false);
    expect(visible(task)).toBe(true);
  });

  it('keeps overdue and starting-today tasks but excludes the next occurrence', () => {
    const tomorrow = { ...task, dueAt: '2026-09-06T16:00:00.000Z' };
    expect(visible({ ...task, dueAt: '2026-09-05T01:00:00.000Z' })).toBe(true);
    expect(visible({ ...tomorrow, startAt: task.dueAt })).toBe(true);
    expect(visible({ ...tomorrow, recurrenceKind: 'daily', status: 'todo' })).toBe(false);
  });
});

describe('isOverdue / startOfLocalDayIso', () => {
  it('all-day due today at 15:00 local is not overdue', () => {
    const tz = 'America/Los_Angeles';
    const now = new Date('2026-09-06T22:00:00.000Z');
    const dueAt = startOfLocalDayIso(tz, now);
    expect(localDateStamp(tz, now)).toBe('2026-09-06');
    expect(localDateStamp(tz, new Date(dueAt))).toBe('2026-09-06');
    expect(isOverdue(sample({ dueAt, timezone: tz, isAllDay: true }), now)).toBe(false);
  });

  it('Asia/Shanghai create-today local-date equals today (not UTC midnight)', () => {
    const tz = 'Asia/Shanghai';
    const now = new Date('2026-09-06T10:00:00.000Z');
    const dueAt = startOfLocalDayIso(tz, now);
    expect(localDateStamp(tz, now)).toBe('2026-09-06');
    expect(localDateStamp(tz, new Date(dueAt))).toBe('2026-09-06');
    expect(dueAt).toBe('2026-09-05T16:00:00.000Z');
    expect(isOverdue(sample({ dueAt, timezone: tz }), now)).toBe(false);
  });

  it('America/Los_Angeles evening create stays on that local date', () => {
    const tz = 'America/Los_Angeles';
    const now = new Date('2026-09-07T02:00:00.000Z');
    const dueAt = startOfLocalDayIso(tz, now);
    expect(localDateStamp(tz, now)).toBe('2026-09-06');
    expect(localDateStamp(tz, new Date(dueAt))).toBe('2026-09-06');
    expect(dueAt).toBe('2026-09-06T07:00:00.000Z');
    expect(isOverdue(sample({ dueAt, timezone: tz }), now)).toBe(false);
  });

  it('America/Los_Angeles DST spring-forward midnight is still that local date', () => {
    const tz = 'America/Los_Angeles';
    const now = new Date('2026-03-08T20:00:00.000Z');
    const dueAt = startOfLocalDayIso(tz, now);
    expect(localDateStamp(tz, now)).toBe('2026-03-08');
    expect(localDateStamp(tz, new Date(dueAt))).toBe('2026-03-08');
    expect(isOverdue(sample({ dueAt, timezone: tz }), now)).toBe(false);
  });

  it('yesterday local date is overdue', () => {
    const tz = 'Asia/Shanghai';
    const now = new Date('2026-09-06T10:00:00.000Z');
    const dueAt = startOfLocalDayIso(tz, new Date('2026-09-05T10:00:00.000Z'));
    expect(isOverdue(sample({ dueAt, timezone: tz }), now)).toBe(true);
  });
});

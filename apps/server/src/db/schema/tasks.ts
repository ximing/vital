import { type SQL, sql } from 'drizzle-orm';
import {
  bigint,
  boolean,
  char,
  check,
  customType,
  index,
  integer,
  pgTable,
  smallint,
  text,
  timestamp,
  unique,
  uniqueIndex,
  uuid,
  varchar,
} from 'drizzle-orm/pg-core';

const tsvector = customType<{ data: string }>({
  dataType() {
    return 'tsvector';
  },
});

export const tasks = pgTable(
  'tasks',
  {
    id: char('id', { length: 36 }).primaryKey(),
    userId: char('user_id', { length: 36 }).notNull(),
    listId: char('list_id', { length: 36 }).notNull(),
    parentId: char('parent_id', { length: 36 }),
    /** Owning thread. No FK — ownership enforced in the service layer. */
    outcomeId: char('outcome_id', { length: 36 }),
    estimateMinutes: integer('estimate_minutes'),
    /** Remaining work may occupy non-contiguous slots. Default is a single contiguous gap. */
    splitAllowed: boolean('split_allowed').notNull().default(false),
    /** How many times dueAt was pushed strictly forward. */
    deferCount: integer('defer_count').notNull().default(0),
    /** User opted this task in for agent-drafted execution plans. */
    delegable: boolean('delegable').notNull().default(false),
    /** Habit instance linkage (spawned by the habits engine). */
    habitId: char('habit_id', { length: 36 }),
    /** 1-based sequence within the habit's day. */
    habitSeq: integer('habit_seq'),
    /** `{habitId}:{yyyymmdd}:{seq}` — idempotent spawn key, in the user's timezone. */
    habitKey: varchar('habit_key', { length: 80 }),
    /**
     * Device calendar instance, `mac|ios|android:` plus the calendar id.
     * Kept after the user deletes the task so the next sync does not recreate it.
     * Cleared when the calendar event itself disappears.
     */
    calendarKey: varchar('calendar_key', { length: 200 }),
    /** Native Mac owners. Null for legacy/non-Mac, [] for an unclaimed migrated key. */
    calendarInstallationIds: uuid('calendar_installation_ids').array(),
    /** Retries of an explicitly undone client intent must never complete it again. */
    undoneOperationIds: uuid('undone_operation_ids').array(),
    /**
     * End of a device-calendar block. startAt and dueAt stay the start.
     * Null when the mirror only has a point in time.
     */
    calendarEndAt: timestamp('calendar_end_at', { withTimezone: true, mode: 'date' }),
    /** Set when a confirmed schedule plan wrote this task's clock time. */
    agentScheduled: boolean('agent_scheduled').notNull().default(false),
    /** Milestone of its outcome. Only meaningful when outcomeId is set. */
    isMilestone: boolean('is_milestone').notNull().default(false),
    title: varchar('title', { length: 500 }).notNull(),
    notesMd: text('notes_md').notNull().default(''),
    status: varchar('status', { length: 16 }).notNull().default('todo'),
    priority: smallint('priority').notNull().default(3),
    pinned: boolean('pinned').notNull().default(false),
    dueAt: timestamp('due_at', { withTimezone: true, mode: 'date' }),
    startAt: timestamp('start_at', { withTimezone: true, mode: 'date' }),
    reminderMode: varchar('reminder_mode', { length: 16 }),
    reminderOffsetMinutes: smallint('reminder_offset_minutes'),
    reminderAt: timestamp('reminder_at', { withTimezone: true, mode: 'date' }),
    isAllDay: boolean('is_all_day').notNull().default(false),
    timezone: varchar('timezone', { length: 64 }).notNull(),
    recurrenceRrule: text('recurrence_rrule'),
    recurrenceKind: varchar('recurrence_kind', { length: 32 }),
    recurrenceDtstart: timestamp('recurrence_dtstart', { withTimezone: true, mode: 'date' }),
    completedAt: timestamp('completed_at', { withTimezone: true, mode: 'date' }),
    sortOrder: bigint('sort_order', { mode: 'number' }).notNull().default(0),
    deletedAt: timestamp('deleted_at', { withTimezone: true, mode: 'date' }),
    searchTsv: tsvector('search_tsv')
      .notNull()
      .generatedAlwaysAs(
        (): SQL =>
          sql`setweight(to_tsvector('simple', coalesce(${tasks.title}, '')), 'A') || setweight(to_tsvector('simple', coalesce(${tasks.notesMd}, '')), 'B')`,
      ),
    createdAt: timestamp('created_at', { withTimezone: true, mode: 'date' }).notNull().defaultNow(),
    updatedAt: timestamp('updated_at', { withTimezone: true, mode: 'date' }).notNull().defaultNow(),
  },
  (t) => [
    index('idx_tasks_user_list_sort').on(t.userId, t.listId, t.sortOrder),
    index('idx_tasks_user_status_due').on(t.userId, t.status, t.dueAt),
    index('idx_tasks_user_updated').on(t.userId, t.updatedAt),
    index('idx_tasks_user_outcome').on(t.userId, t.outcomeId),
    index('idx_tasks_user_parent').on(t.userId, t.parentId),
    index('idx_tasks_user_habit')
      .on(t.userId, t.habitId)
      .where(sql`${t.habitId} IS NOT NULL`),
    index('idx_tasks_live_status_due')
      .on(t.userId, t.status, t.dueAt)
      .where(sql`${t.deletedAt} IS NULL`),
    /** Worker heal scan: open tasks that may need a remind/due outbox row. */
    index('idx_tasks_open_notify')
      .on(t.id)
      .where(
        sql`${t.deletedAt} IS NULL AND ${t.status} IN ('todo', 'doing') AND (${t.dueAt} IS NOT NULL OR ${t.reminderAt} IS NOT NULL OR ${t.reminderMode} IN ('due', 'offset', 'custom'))`,
      ),
    uniqueIndex('idx_tasks_habit_key')
      .on(t.habitKey)
      .where(sql`${t.habitKey} IS NOT NULL`),
    uniqueIndex('idx_tasks_user_calendar_key')
      .on(t.userId, t.calendarKey)
      .where(sql`${t.calendarKey} IS NOT NULL`),
    index('idx_tasks_search_tsv').using('gin', t.searchTsv),
    index('idx_tasks_title_trgm').using('gin', sql`${t.title} gin_trgm_ops`),
    check('tasks_status_check', sql`${t.status} IN ('todo', 'doing', 'done', 'canceled')`),
    check('tasks_priority_check', sql`${t.priority} BETWEEN 0 AND 3`),
    check('tasks_reminder_mode_check', sql`${t.reminderMode} IS NULL OR ${t.reminderMode} IN ('none', 'due', 'offset', 'custom')`),
    check('tasks_recurrence_kind_check', sql`${t.recurrenceKind} IS NULL OR ${t.recurrenceKind} IN ('daily', 'weekly', 'monthly', 'yearly', 'weekdays', 'weekends', 'holidays', 'legal_workdays')`),
  ],
);

export const taskCompletions = pgTable(
  'task_completions',
  {
    id: char('id', { length: 36 }).primaryKey(),
    taskId: char('task_id', { length: 36 }).notNull(),
    occurrenceAt: timestamp('occurrence_at', { withTimezone: true, mode: 'date' }).notNull(),
    completedAt: timestamp('completed_at', { withTimezone: true, mode: 'date' }).notNull(),
    dueWasNull: boolean('due_was_null').notNull(),
  },
  (t) => [unique('task_completions_task_occurrence_uidx').on(t.taskId, t.occurrenceAt)],
);

export type TaskRow = typeof tasks.$inferSelect;
export type NewTask = typeof tasks.$inferInsert;
export type TaskCompletionRow = typeof taskCompletions.$inferSelect;
export type NewTaskCompletion = typeof taskCompletions.$inferInsert;

import { z } from 'zod';
import { ianaTimezoneSchema } from './auth.js';
import { listIdSchema, smartListIdSchema, uuidSchema } from './lists.js';
import { tagIdsSchema } from './tags.js';

export const taskStatusSchema = z.enum(['todo', 'doing', 'done', 'canceled']);
export type TaskStatus = z.infer<typeof taskStatusSchema>;

export const taskPrioritySchema = z.union([
  z.literal(0),
  z.literal(1),
  z.literal(2),
  z.literal(3),
]);
export type TaskPriority = z.infer<typeof taskPrioritySchema>;

export const reminderModeSchema = z.enum(['none', 'due', 'offset', 'custom']);
export type ReminderMode = z.infer<typeof reminderModeSchema>;

export const reminderOffsetMinutesSchema = z.union([
  z.literal(5),
  z.literal(15),
  z.literal(30),
  z.literal(60),
  z.literal(1440),
]);
export type ReminderOffsetMinutes = z.infer<typeof reminderOffsetMinutesSchema>;

export const recurrenceKindSchema = z.enum([
  'daily',
  'weekly',
  'monthly',
  'yearly',
  'weekdays',
  'weekends',
  'holidays',
  'legal_workdays',
]);
export type RecurrenceKind = z.infer<typeof recurrenceKindSchema>;

const isoDateTimeSchema = z.string().datetime({ offset: true });
const ymdSchema = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);

function dueYmdExclusive(
  value: { dueYmd?: string | undefined; dueAt?: string | null | undefined },
  ctx: z.RefinementCtx,
): void {
  if (value.dueYmd !== undefined && value.dueAt !== undefined) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['dueYmd'],
      message: 'dueYmd and dueAt are mutually exclusive',
    });
  }
}

/** Open-task duplicate hint, attached only on create/convert responses. */
export interface SimilarTaskHit {
  id: string;
  title: string;
}

export interface Task {
  id: string;
  listId: string;
  parentId: string | null;
  /** Owning thread (outcome), optional — orthogonal to listId. */
  outcomeId: string | null;
  title: string;
  notes: string;
  status: TaskStatus;
  priority: TaskPriority;
  pinned: boolean;
  /** Estimated effort in minutes, optional. */
  estimateMinutes: number | null;
  /** How many times dueAt has been pushed forward. */
  deferCount: number;
  /** User opted this task in for agent-drafted execution plans. */
  delegable: boolean;
  /** Set when this task is a habit instance. */
  habitId: string | null;
  /** 1-based sequence within the habit's day (count habits). */
  habitSeq: number | null;
  /** Set when this task mirrors a device calendar event. */
  calendarKey?: string | null;
  /** True after a confirmed schedule plan set the clock time. */
  agentScheduled?: boolean;
  /** Milestone of its outcome. Absent on older payloads means false. */
  isMilestone?: boolean;
  dueAt: string | null;
  startAt: string | null;
  reminderMode: ReminderMode | null;
  reminderOffsetMinutes: ReminderOffsetMinutes | null;
  reminderAt: string | null;
  isAllDay: boolean;
  timezone: string;
  recurrence: string | null;
  recurrenceKind: RecurrenceKind | null;
  recurrenceDtstart: string | null;
  completedAt: string | null;
  /**
   * Latest completion row when `status` is `done`. Null otherwise.
   * Checkbox uncomplete sends this to `POST /tasks/:id/uncomplete`.
   */
  completionId?: string | null;
  sortOrder: number;
  tagIds: string[];
  deletedAt: string | null;
  createdAt: string;
  updatedAt: string;
  /** Present on create responses when open-task duplicate detection found hits. */
  similarOpenTasks?: SimilarTaskHit[];
}

export interface TaskCollection {
  items: Task[];
  nextCursor: string | null;
}

/** Open-task counts keyed by list id (user lists and smart:list ids). */
export interface TaskCounts {
  counts: Record<string, number>;
}

export interface CompleteTaskResponse {
  task: Task;
  undo: { completionId: string };
}

export const uncompleteTaskInputSchema = z.object({
  completionId: uuidSchema,
});
export type UncompleteTaskInput = z.infer<typeof uncompleteTaskInputSchema>;

export const createTaskInputSchema = z.object({
  title: z.string().trim().min(1).max(500),
  listId: uuidSchema,
  parentId: uuidSchema.nullable().optional(),
  outcomeId: uuidSchema.nullable().optional(),
  notes: z.string().max(50_000).optional(),
  status: z.enum(['todo', 'doing', 'canceled']).optional(),
  priority: taskPrioritySchema.optional(),
  pinned: z.boolean().optional(),
  estimateMinutes: z.number().int().min(0).max(100000).nullable().optional(),
  dueAt: isoDateTimeSchema.nullable().optional(),
  startAt: isoDateTimeSchema.nullable().optional(),
  reminderMode: reminderModeSchema.optional(),
  reminderOffsetMinutes: reminderOffsetMinutesSchema.nullable().optional(),
  reminderAt: isoDateTimeSchema.nullable().optional(),
  isAllDay: z.boolean().optional(),
  timezone: ianaTimezoneSchema.optional(),
  /** YYYY-MM-DD in `timezone` (account default). All-day unless `isAllDay` is false. Mutually exclusive with `dueAt`. */
  dueYmd: ymdSchema.optional(),
  recurrence: z.string().trim().min(1).max(500).nullable().optional(),
  recurrenceKind: recurrenceKindSchema.nullable().optional(),
  tagIds: tagIdsSchema.optional(),
}).superRefine((value, ctx) => {
  dueYmdExclusive(value, ctx);
  if (value.reminderMode === 'offset' && value.reminderOffsetMinutes === undefined) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['reminderOffsetMinutes'], message: 'offset required' });
  }
  if (value.reminderMode === 'custom' && value.reminderAt === undefined) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['reminderAt'], message: 'custom reminder required' });
  }
});
export type CreateTaskInput = z.infer<typeof createTaskInputSchema>;

export const patchTaskInputSchema = z
  .object({
    // Editors can opt into conditional writes using the timestamp returned by GET /tasks/:id.
    expectedUpdatedAt: isoDateTimeSchema.optional(),
    title: z.string().trim().min(1).max(500).optional(),
    listId: uuidSchema.optional(),
    outcomeId: uuidSchema.nullable().optional(),
    notes: z.string().max(50_000).nullable().optional(),
    status: z.enum(['todo', 'doing', 'canceled']).optional(),
    priority: taskPrioritySchema.optional(),
    pinned: z.boolean().optional(),
    delegable: z.boolean().optional(),
    agentScheduled: z.boolean().optional(),
    isMilestone: z.boolean().optional(),
    estimateMinutes: z.number().int().min(0).max(100000).nullable().optional(),
    dueAt: isoDateTimeSchema.nullable().optional(),
    startAt: isoDateTimeSchema.nullable().optional(),
    reminderMode: reminderModeSchema.nullable().optional(),
    reminderOffsetMinutes: reminderOffsetMinutesSchema.nullable().optional(),
    reminderAt: isoDateTimeSchema.nullable().optional(),
    isAllDay: z.boolean().optional(),
    timezone: ianaTimezoneSchema.optional(),
    dueYmd: ymdSchema.optional(),
    recurrence: z.string().trim().min(1).max(500).nullable().optional(),
    recurrenceKind: recurrenceKindSchema.nullable().optional(),
    tagIds: tagIdsSchema.optional(),
  })
  .refine((value) => Object.entries(value).some(([key, item]) => key !== 'expectedUpdatedAt' && item !== undefined), {
    message: 'at least one field required',
  })
  .superRefine((value, ctx) => {
    dueYmdExclusive(value, ctx);
  });
export type PatchTaskInput = z.infer<typeof patchTaskInputSchema>;

export const listTasksQuerySchema = z.object({
  listId: listIdSchema,
  scope: z.enum(['afterToday', 'completedToday']).optional(),
  cursor: z.string().min(1).optional(),
  limit: z
    .string()
    .optional()
    .transform((value) => (value === undefined ? 50 : Number(value)))
    .pipe(z.number().int().min(1).max(100)),
});
export type ListTasksQuery = z.infer<typeof listTasksQuerySchema>;

export const calendarQuerySchema = z.object({
  from: isoDateTimeSchema,
  to: isoDateTimeSchema,
});
export type CalendarQuery = z.infer<typeof calendarQuerySchema>;

export interface CalendarInstance {
  taskId: string;
  listId: string;
  title: string;
  /** Block start, or the point in time when `endsAt` is null. */
  occurrenceAt: string;
  /**
   * End of a timed block. Null for a point in time or an all-day occurrence.
   * A device-calendar mirror keeps `startAt` and `dueAt` on the start and
   * stores this end separately; a user task uses `dueAt` when it is later.
   */
  endsAt: string | null;
  /** Set when this occurrence is a habit instance. */
  habitId: string | null;
  /**
   * Set when this occurrence mirrors a device calendar event.
   * The schedule grid does not move or resize those rows.
   */
  calendarKey: string | null;
  isAllDay: boolean;
  status: TaskStatus;
  priority: TaskPriority;
  pinned: boolean;
}

export interface CalendarResponse {
  instances: CalendarInstance[];
}

export const reorderTasksInputSchema = z.object({
  listId: uuidSchema,
  parentId: uuidSchema.nullable().optional(),
  orderedIds: z.array(uuidSchema).min(1),
});
export type ReorderTasksInput = z.infer<typeof reorderTasksInputSchema>;

/** Natural-language create: server fills title/due/priority/notes via the user's LLM. */
export const createTaskFromTextInputSchema = z.object({
  text: z.string().trim().min(1).max(2000),
  listId: uuidSchema.optional(),
  smartListId: smartListIdSchema.optional(),
  timezone: ianaTimezoneSchema.optional(),
  status: z.enum(['todo', 'doing']).optional(),
  priority: taskPrioritySchema.optional(),
  dueYmd: ymdSchema.optional(),
});
export type CreateTaskFromTextInput = z.infer<typeof createTaskFromTextInputSchema>;

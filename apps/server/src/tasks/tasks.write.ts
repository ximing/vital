import { randomUUID } from 'node:crypto';
import {
  llmReady,
  type CompleteTaskResponse,
  type CreateTaskFromTextInput,
  type CreateTaskInput,
  type PatchTaskInput,
  type ReorderTasksInput,
  type Task,
  type TaskDraftTrigger,
  type UncompleteTaskInput,
} from '@vital/dto';
import { and, desc, eq, gte, isNotNull, isNull, lt, or, sql } from 'drizzle-orm';
import { toAgentActionDto } from '../agent/actions.service.js';
import { recordTaskEdit } from '../agent/edit-events.service.js';
import { executionResult, skipExecution, withExecution } from '../agent/executions.service.js';
import {
  enqueueOutcomeRefresh,
  enqueueTodayLayout,
  enqueueTaskDecompose,
  enqueueTaskDraft,
  hasPendingDecomposeAction,
} from '../agent/jobs.js';
import { markAgentSchedule } from '../agent/scheduling.js';
import { getUserEntity } from '../auth/auth.service.js';
import {
  syncContinuityOnTaskComplete,
  syncContinuityOnTaskUncomplete,
} from '../continuity/dependencies.service.js';
import { getDb, type Database } from '../db/index.js';
import { isUniqueViolation } from '../db/pg.js';
import {
  agentActions,
  agentJobs,
  habits,
  inboxItems,
  taskCompletions,
  tasks,
  type NewTask,
  type TaskRow,
} from '../db/schema.js';
import { AppError } from '../errors.js';
import { spawnNextOnComplete } from '../habits/habits.service.js';
import { getInboxList, getOwnedListOr404, listLists, SORT_GAP } from '../lists/lists.service.js';
import {
  buildCreateInputFromIntent,
  interpretTaskText,
  type ExtractedTask,
} from '../llm/parse-task.js';
import { loadLlmPublic } from '../llm/settings.service.js';
import { syncTaskNotifications } from '../notifications/outbox.js';
import { isDefer, needsDecomposition } from '../outcomes/rule-engine.js';
import { assertOwnedOutcomeId } from '../outcomes/shared.js';
import { assertOwnedTagIds, listTags } from '../tags/tags.service.js';
import { nextSortOrder } from './sort-order.js';
import {
  isRecurring,
  resolveCreateSchedule,
  resolvePatchSchedule,
  rollCompletionSchedule,
  shiftBy,
} from './schedule.js';
import { getOwnedTaskOr404 } from './tasks.read.js';
import { dtoOf, fireIndexTask, fireRemoveTaskIndex, replaceTags } from './tasks.shared.js';

export type TaskTx = Pick<Database, 'insert' | 'update' | 'delete' | 'select'>;

/** DB writes only. Caller owns the transaction and any post-commit index. */
export async function createTaskInTx(
  tx: TaskTx,
  userId: string,
  input: CreateTaskInput,
  taskId: string = randomUUID(),
): Promise<TaskRow> {
  const user = await getUserEntity(userId);
  let listId = input.listId;
  let parentId: string | null = input.parentId ?? null;
  if (parentId) {
    const parent = await getOwnedTaskOr404(userId, parentId);
    if (parent.parentId) throw AppError.of(400, 'VALIDATION_ERROR');
    if (input.listId !== parent.listId) throw AppError.of(400, 'VALIDATION_ERROR');
    listId = parent.listId;
    parentId = parent.id;
  } else {
    await getOwnedListOr404(userId, listId);
  }
  if (parentId && input.pinned) throw AppError.of(400, 'VALIDATION_ERROR');
  if (input.tagIds !== undefined) await assertOwnedTagIds(userId, input.tagIds);
  if (input.outcomeId) await assertOwnedOutcomeId(userId, input.outcomeId);

  const zone = input.timezone ?? user.timezone;
  const {
    isAllDay,
    dueAt,
    startAt,
    reminderMode,
    reminderOffsetMinutes,
    reminderAt,
    recurrence,
    recurrenceDtstart,
    recurrenceKind,
  } = resolveCreateSchedule(input, zone);

  const now = new Date();
  const row: NewTask = {
    id: taskId,
    userId,
    listId,
    parentId,
    outcomeId: input.outcomeId ?? null,
    estimateMinutes: input.estimateMinutes ?? null,
    title: input.title,
    notesMd: input.notes ?? '',
    status: input.status ?? 'todo',
    priority: input.priority ?? 3,
    pinned: input.pinned ?? false,
    dueAt,
    startAt,
    reminderMode,
    reminderOffsetMinutes,
    reminderAt,
    isAllDay,
    timezone: zone,
    recurrenceRrule: recurrence,
    recurrenceKind,
    recurrenceDtstart,
    completedAt: null,
    sortOrder: await nextSortOrder(listId, parentId, tx),
    deletedAt: null,
    createdAt: now,
    updatedAt: now,
  };
  await markAgentSchedule(tx, userId, 'outcome.cluster', { now });
  await tx.insert(tasks).values(row);
  if (input.tagIds !== undefined) await replaceTags(row.id, input.tagIds, tx);
  await syncTaskNotifications(
    {
      id: row.id,
      userId: row.userId,
      listId: row.listId,
      title: row.title,
      status: row.status ?? 'todo',
      dueAt: row.dueAt ?? null,
      reminderMode: row.reminderMode ?? null,
      reminderOffsetMinutes: row.reminderOffsetMinutes ?? null,
      reminderAt: row.reminderAt ?? null,
      isAllDay: row.isAllDay ?? false,
      timezone: row.timezone,
      deletedAt: row.deletedAt ?? null,
      createdAt: row.createdAt,
    },
    user,
    now,
    tx,
  );
  if (row.outcomeId) await enqueueOutcomeRefresh(tx, userId, row.outcomeId, now);
  const [created] = await tx.select().from(tasks).where(eq(tasks.id, row.id)).limit(1);
  if (!created) throw AppError.of(500, 'INTERNAL_ERROR');
  return created;
}

export async function createTask(
  userId: string,
  input: CreateTaskInput,
  taskId?: string,
): Promise<Task> {
  // A retry can arrive while the first write is still in flight. Losing the
  // PK race rolls back the whole transaction, including notifications and tags.
  let created: TaskRow;
  try {
    created = await getDb().transaction((tx) => createTaskInTx(tx, userId, input, taskId));
  } catch (error) {
    if (!taskId || !isUniqueViolation(error)) throw error;
    return dtoOf(await getOwnedTaskOr404(userId, taskId));
  }
  fireIndexTask(created);
  return dtoOf(created);
}

export async function createTaskFromText(
  userId: string,
  input: CreateTaskFromTextInput,
): Promise<Task> {
  return withExecution({ userId, capability: 'task.parse' }, async () => {
    const user = await getUserEntity(userId);
    const inbox = await getInboxList(userId);
    if (input.listId !== undefined) await getOwnedListOr404(userId, input.listId);
    const lists = await listLists(userId);
    const tags = await listTags(userId);
    const zone = input.timezone ?? user.timezone;
    const now = new Date();
    let extracted: ExtractedTask | null = null;
    if (llmReady(await loadLlmPublic(userId), 'task.parse')) {
      extracted = await interpretTaskText({
        text: input.text,
        user,
        timezone: zone,
        now,
        lists: lists.items,
        tags: tags.items,
        ...(input.smartListId !== undefined ? { smartListId: input.smartListId } : {}),
      });
    }
    const payload = buildCreateInputFromIntent(input, extracted, {
      lists: lists.items,
      tags: tags.items,
      inboxId: inbox.id,
      now,
    });
    const task = await createTask(userId, payload);
    if (extracted === null) skipExecution('NO_MODEL');
    executionResult({ targetType: 'task', targetId: task.id, resultSummary: task.title });
    return task;
  });
}

export async function patchTask(userId: string, id: string, input: PatchTaskInput): Promise<Task> {
  const task = await getOwnedTaskOr404(userId, id);
  const conditional = input.expectedUpdatedAt !== undefined;
  if (input.expectedUpdatedAt && Date.parse(input.expectedUpdatedAt) !== task.updatedAt.getTime()) {
    throw AppError.of(409, 'TASK_VERSION_CONFLICT');
  }
  if (input.pinned && task.parentId) throw AppError.of(400, 'VALIDATION_ERROR');
  if (input.delegable === true && (task.status === 'done' || task.status === 'canceled')) {
    throw AppError.of(400, 'VALIDATION_ERROR');
  }
  if (input.tagIds !== undefined) await assertOwnedTagIds(userId, input.tagIds);
  if (input.outcomeId) await assertOwnedOutcomeId(userId, input.outcomeId);
  if (input.listId !== undefined && task.parentId && input.listId !== task.listId) {
    throw AppError.of(400, 'VALIDATION_ERROR');
  }
  if (input.listId !== undefined && input.listId !== task.listId) {
    await getOwnedListOr404(userId, input.listId);
  }

  const {
    zone,
    isAllDay,
    dueAt,
    startAt,
    reminderMode,
    reminderOffsetMinutes,
    reminderAt,
    recurrence,
    recurrenceDtstart,
    recurrenceKind,
    dueTouched,
    scheduleTouched,
    oldDue,
  } = resolvePatchSchedule(task, input);

  const now = new Date(Math.max(Date.now(), task.updatedAt.getTime() + 1));
  const deferred = isDefer(oldDue, dueTouched ? dueAt : undefined, now);
  // Only columns this request decided. A title/notes/priority patch must not
  // write the schedule snapshot it read, or an overlapping due-date patch loses.
  const patch: Partial<TaskRow> = {};
  if (scheduleTouched) {
    patch.timezone = zone;
    patch.isAllDay = isAllDay;
    patch.dueAt = dueAt;
    patch.startAt = startAt;
    patch.reminderMode = reminderMode;
    patch.reminderOffsetMinutes = reminderOffsetMinutes;
    patch.reminderAt = reminderAt;
    patch.recurrenceRrule = recurrence;
    patch.recurrenceKind = recurrenceKind;
    patch.recurrenceDtstart = recurrenceDtstart;
    if (deferred) patch.deferCount = task.deferCount + 1;
  }
  if (input.title !== undefined) patch.title = input.title;
  if (input.notes !== undefined) patch.notesMd = input.notes ?? '';
  if (input.status !== undefined) patch.status = input.status;
  if (input.priority !== undefined) patch.priority = input.priority;
  if (input.pinned !== undefined) patch.pinned = input.pinned;
  if (input.listId !== undefined) patch.listId = input.listId;
  if (input.outcomeId !== undefined) patch.outcomeId = input.outcomeId;
  if (input.estimateMinutes !== undefined) patch.estimateMinutes = input.estimateMinutes;
  if (input.delegable !== undefined) patch.delegable = input.delegable;
  if (input.isMilestone === true) {
    const outcomeId = input.outcomeId !== undefined ? input.outcomeId : task.outcomeId;
    if (!outcomeId) throw AppError.of(400, 'VALIDATION_ERROR');
  }
  if (input.isMilestone !== undefined) patch.isMilestone = input.isMilestone;
  if (input.agentScheduled !== undefined) {
    patch.agentScheduled = input.agentScheduled;
  } else if (
    task.agentScheduled &&
    (input.dueAt !== undefined ||
      input.dueYmd !== undefined ||
      input.startAt !== undefined ||
      input.isAllDay !== undefined)
  ) {
    patch.agentScheduled = false;
  }

  const user = await getUserEntity(userId);
  const updated = await getDb().transaction(async (tx) => {
    await markAgentSchedule(tx, userId, 'outcome.cluster', { now });
    // User edit events feed memory.distill; agent writes bypass this call.
    await recordTaskEdit(
      tx,
      userId,
      task.id,
      {
        title: task.title,
        dueAt: task.dueAt,
        priority: task.priority,
        estimateMinutes: task.estimateMinutes,
        outcomeId: task.outcomeId,
      },
      {
        ...(patch.title !== undefined ? { title: patch.title } : {}),
        // The computed instant also moves on isAllDay/timezone snaps — still a due change.
        dueAt,
        ...(patch.priority !== undefined ? { priority: patch.priority } : {}),
        ...(patch.estimateMinutes !== undefined ? { estimateMinutes: patch.estimateMinutes } : {}),
        ...(patch.outcomeId !== undefined ? { outcomeId: patch.outcomeId } : {}),
      },
    );
    // Check the version at UPDATE time too. PostgreSQL can store finer timestamps
    // than the millisecond precision of Task.updatedAt in the wire format.
    const sameVersion = conditional
      ? and(gte(tasks.updatedAt, task.updatedAt), lt(tasks.updatedAt, new Date(task.updatedAt.getTime() + 1)))
      : undefined;
    // Legacy clients can save without a version. Advance from the locked row
    // so two such saves can never expose an identical version to a third client.
    const nextVersion = sql`greatest(${now.toISOString()}::timestamptz, ${tasks.updatedAt} + interval '1 millisecond')`;
    const [current] = await tx
      .update(tasks)
      .set({ ...patch, updatedAt: nextVersion })
      .where(and(eq(tasks.id, task.id), eq(tasks.userId, userId), isNull(tasks.deletedAt), sameVersion))
      .returning();
    if (!current) {
      if (conditional) throw AppError.of(409, 'TASK_VERSION_CONFLICT');
      throw AppError.of(404, 'TASK_NOT_FOUND');
    }
    if (input.listId !== undefined && input.listId !== task.listId && !task.parentId) {
      await tx
        .update(tasks)
        .set({ listId: input.listId, updatedAt: nextVersion })
        .where(and(eq(tasks.parentId, task.id), eq(tasks.userId, userId)));
    }
    if (input.tagIds !== undefined) await replaceTags(task.id, input.tagIds, tx);
    await syncTaskNotifications(
      {
        id: current.id,
        userId: current.userId,
        listId: current.listId,
        title: current.title,
        status: current.status,
        dueAt: current.dueAt,
        reminderMode: current.reminderMode,
        reminderOffsetMinutes: current.reminderOffsetMinutes,
        reminderAt: current.reminderAt,
        isAllDay: current.isAllDay,
        timezone: current.timezone,
        deletedAt: current.deletedAt,
        createdAt: current.createdAt,
      },
      user,
      now,
      tx,
    );
    const nextOutcomeId = input.outcomeId !== undefined ? input.outcomeId : task.outcomeId;
    if (nextOutcomeId) await enqueueOutcomeRefresh(tx, userId, nextOutcomeId, now);
    if (input.outcomeId !== undefined && task.outcomeId && task.outcomeId !== nextOutcomeId) {
      await enqueueOutcomeRefresh(tx, userId, task.outcomeId, now);
    }
    if (
      deferred &&
      needsDecomposition(task.deferCount + 1) &&
      !(await hasPendingDecomposeAction(tx, task.id, userId))
    ) {
      await enqueueTaskDecompose(tx, userId, task.id, now);
    }
    return current;
  });
  fireIndexTask(updated);
  return dtoOf(updated);
}

function assertDraftable(task: TaskRow): void {
  if (!task.delegable || task.status === 'done' || task.status === 'canceled') {
    throw AppError.of(400, 'VALIDATION_ERROR');
  }
}

async function pendingDraftAction(userId: string, taskId: string) {
  const [pending] = await getDb()
    .select()
    .from(agentActions)
    .where(
      and(
        eq(agentActions.userId, userId),
        eq(agentActions.targetType, 'task'),
        eq(agentActions.targetId, taskId),
        eq(agentActions.actionType, 'task.draft'),
        eq(agentActions.feedback, 'pending'),
      ),
    )
    .limit(1);
  return pending ?? null;
}

/**
 * Read-only view of the draft job for a delegable task. Does not enqueue.
 * Used by the web detail pane to restore "起草中" / failure after remount.
 */
export async function getTaskDraft(userId: string, id: string): Promise<TaskDraftTrigger> {
  const task = await getOwnedTaskOr404(userId, id);
  assertDraftable(task);
  const pending = await pendingDraftAction(userId, task.id);
  if (pending) return { status: 'pending', action: toAgentActionDto(pending) };

  const [job] = await getDb()
    .select()
    .from(agentJobs)
    .where(and(eq(agentJobs.userId, userId), eq(agentJobs.dedupKey, `task.draft:${task.id}`)))
    .limit(1);
  if (!job) return { status: 'idle', action: null };
  if (job.status === 'pending' || job.status === 'running')
    return { status: 'queued', action: null };
  if (job.status === 'failed' || job.lastError) return { status: 'failed', action: null };

  const [anyAction] = await getDb()
    .select({ id: agentActions.id })
    .from(agentActions)
    .where(
      and(
        eq(agentActions.userId, userId),
        eq(agentActions.targetType, 'task'),
        eq(agentActions.targetId, task.id),
        eq(agentActions.actionType, 'task.draft'),
      ),
    )
    .limit(1);
  if (!anyAction) return { status: 'failed', action: null };
  return { status: 'idle', action: null };
}

/**
 * Manual trigger: the user asks the agent to draft an execution plan for a
 * delegable task. Idempotent — an existing pending draft is returned as-is;
 * otherwise a task.draft job is (re)armed and runs in the worker.
 */
export async function requestTaskDraft(userId: string, id: string): Promise<TaskDraftTrigger> {
  const task = await getOwnedTaskOr404(userId, id);
  assertDraftable(task);
  const pending = await pendingDraftAction(userId, task.id);
  if (pending) return { status: 'pending', action: toAgentActionDto(pending) };
  await enqueueTaskDraft(getDb(), userId, task.id, new Date());
  return { status: 'queued', action: null };
}

export async function deleteTask(userId: string, id: string): Promise<void> {
  const task = await getOwnedTaskOr404(userId, id);
  const user = await getUserEntity(userId);
  const now = new Date();
  const removedIds: string[] = [task.id];
  await getDb().transaction(async (tx) => {
    await markAgentSchedule(tx, userId, 'outcome.cluster', { now });
    if (task.parentId) {
      await tx.update(tasks).set({ deletedAt: now, updatedAt: now }).where(eq(tasks.id, task.id));
      await syncTaskNotifications({ ...task, deletedAt: now }, user, now, tx);
      if (task.outcomeId) await enqueueOutcomeRefresh(tx, userId, task.outcomeId, now);
      return;
    }
    const children = await tx
      .select()
      .from(tasks)
      .where(and(eq(tasks.parentId, task.id), eq(tasks.userId, userId)));
    removedIds.push(...children.map((child) => child.id));
    await tx
      .update(tasks)
      .set({ deletedAt: now, updatedAt: now })
      .where(and(eq(tasks.userId, userId), or(eq(tasks.id, task.id), eq(tasks.parentId, task.id))));
    await syncTaskNotifications({ ...task, deletedAt: now }, user, now, tx);
    for (const child of children) {
      await syncTaskNotifications({ ...child, deletedAt: now }, user, now, tx);
    }
    if (task.outcomeId) await enqueueOutcomeRefresh(tx, userId, task.outcomeId, now);
  });
  for (const removedId of removedIds) fireRemoveTaskIndex(removedId);
}

export async function restoreTask(userId: string, id: string): Promise<Task> {
  const task = await getOwnedTaskOr404(userId, id, { includeDeleted: true });
  const user = await getUserEntity(userId);
  const now = new Date();
  // Rows whose index entries were dropped on delete and must be re-indexed.
  // Only deletedAt changes on restore, so the pre-update rows carry the
  // correct payload fields (title/notes/status/...).
  const restored: TaskRow[] = [task];
  await getDb().transaction(async (tx) => {
    await markAgentSchedule(tx, userId, 'outcome.cluster', { now });
    if (task.parentId) {
      await tx.update(tasks).set({ deletedAt: null, updatedAt: now }).where(eq(tasks.id, task.id));
      await syncTaskNotifications({ ...task, deletedAt: null }, user, now, tx);
      if (task.outcomeId) await enqueueOutcomeRefresh(tx, userId, task.outcomeId, now);
      return;
    }
    const children = await tx
      .select()
      .from(tasks)
      .where(
        and(eq(tasks.parentId, task.id), eq(tasks.userId, userId), isNotNull(tasks.deletedAt)),
      );
    restored.push(...children);
    await tx
      .update(tasks)
      .set({ deletedAt: null, updatedAt: now })
      .where(
        and(
          eq(tasks.userId, userId),
          or(eq(tasks.id, task.id), and(eq(tasks.parentId, task.id), isNotNull(tasks.deletedAt))),
        ),
      );
    await syncTaskNotifications({ ...task, deletedAt: null }, user, now, tx);
    for (const child of children) {
      await syncTaskNotifications({ ...child, deletedAt: null }, user, now, tx);
    }
    if (task.outcomeId) await enqueueOutcomeRefresh(tx, userId, task.outcomeId, now);
  });
  for (const row of restored) fireIndexTask(row);
  return dtoOf(await getOwnedTaskOr404(userId, id));
}

export async function completeTask(
  userId: string,
  id: string,
  opts: { skipHabitRelay?: boolean; completionId?: string } = {},
): Promise<CompleteTaskResponse> {
  const task = await getOwnedTaskOr404(userId, id);
  const completionId = opts.completionId ?? randomUUID();
  async function alreadyCompleted(): Promise<boolean> {
    if (!opts.completionId) return false;
    const [existing] = await getDb()
      .select({ id: taskCompletions.id })
      .from(taskCompletions)
      .where(and(eq(taskCompletions.id, completionId), eq(taskCompletions.taskId, task.id)))
      .limit(1);
    return existing !== undefined;
  }
  if (task.undoneOperationIds?.includes(completionId) || (await alreadyCompleted())) {
    return { task: await dtoOf(await getOwnedTaskOr404(userId, id)), undo: { completionId } };
  }
  if (task.status === 'canceled') throw AppError.of(400, 'VALIDATION_ERROR');
  if (task.status === 'done' && !isRecurring(task)) throw AppError.of(409, 'VALIDATION_ERROR');
  const user = await getUserEntity(userId);

  const now = new Date();
  const dueWasNull = task.dueAt === null;
  const occurrenceAt = task.dueAt ?? now;
  const { nextDue, nextStart, nextReminderAt, nextStatus, completedAt, pinRecurrenceDtstart } =
    await rollCompletionSchedule(task, now);

  try {
    await getDb().transaction(async (tx) => {
      await markAgentSchedule(tx, userId, 'outcome.cluster', { now });
      if (opts.completionId) {
        // The paired undo takes the same row lock before removing the completion.
        // Recheck after locking so an intervening undo cannot become a new tick.
        const [current] = await tx
          .select({ undone: tasks.undoneOperationIds })
          .from(tasks)
          .where(and(eq(tasks.id, task.id), eq(tasks.userId, userId), isNull(tasks.deletedAt)))
          .for('update');
        if (!current) throw AppError.of(404, 'TASK_NOT_FOUND');
        if (current.undone?.includes(completionId)) throw AppError.of(409, 'COMPLETION_NOT_LATEST');
      }
      await tx.insert(taskCompletions).values({
        id: completionId,
        taskId: task.id,
        occurrenceAt,
        completedAt: now,
        dueWasNull,
      });
      await tx
        .update(tasks)
        .set({
          dueAt: nextDue,
          startAt: nextStart,
          reminderAt: nextReminderAt,
          status: nextStatus,
          completedAt,
          updatedAt: now,
          ...(pinRecurrenceDtstart ? { recurrenceDtstart: pinRecurrenceDtstart } : {}),
        })
        .where(eq(tasks.id, task.id));
      if (user.convertArchiveOnComplete) {
        await tx
          .update(inboxItems)
          .set({ status: 'archived', updatedAt: now })
          .where(
            and(
              eq(inboxItems.userId, userId),
              eq(inboxItems.convertedTaskId, task.id),
              eq(inboxItems.status, 'converted'),
            ),
          );
      }
      await syncTaskNotifications(
        {
          ...task,
          dueAt: nextDue,
          reminderAt: nextReminderAt,
          status: nextStatus,
        },
        user,
        now,
        tx,
      );
      if (task.outcomeId) await enqueueOutcomeRefresh(tx, userId, task.outcomeId, now);
      await enqueueTodayLayout(tx, userId, now, 'complete');
      if (task.habitId) {
        const [habit] = await tx
          .select({ outcomeId: habits.outcomeId })
          .from(habits)
          .where(eq(habits.id, task.habitId))
          .limit(1);
        if (habit?.outcomeId) await enqueueOutcomeRefresh(tx, userId, habit.outcomeId, now);
      }
      await syncContinuityOnTaskComplete(tx, userId, task, now);
    });
  } catch (err) {
    if (isUniqueViolation(err)) {
      if (await alreadyCompleted()) {
        return { task: await dtoOf(await getOwnedTaskOr404(userId, id)), undo: { completionId } };
      }
      throw AppError.of(409, 'VALIDATION_ERROR');
    }
    throw err;
  }

  const updated = await getOwnedTaskOr404(userId, id);
  fireIndexTask(updated);
  const dto = await dtoOf(updated);
  // Habit relay: completing one count-habit instance spawns the next (rule layer).
  // The tick route opts out — it spawns lazily via ensureOpenTodayInstance so one
  // tick consumes exactly one instance.
  if (!opts.skipHabitRelay) await spawnNextOnComplete(userId, dto, now);
  return { task: dto, undo: { completionId } };
}

export async function uncompleteTask(
  userId: string,
  id: string,
  input: UncompleteTaskInput,
): Promise<Task> {
  const task = await getOwnedTaskOr404(userId, id, { includeDeleted: true });
  if (task.deletedAt) throw AppError.of(404, 'TASK_NOT_FOUND');

  const [completion] = await getDb()
    .select()
    .from(taskCompletions)
    .where(and(eq(taskCompletions.id, input.completionId), eq(taskCompletions.taskId, task.id)))
    .limit(1);
  if (!completion) {
    const current = await getOwnedTaskOr404(userId, id);
    if (current.undoneOperationIds?.includes(input.completionId)) return dtoOf(current);
    throw AppError.of(404, 'NOT_FOUND');
  }

  const now = new Date();
  const restoreNull = completion.dueWasNull && !isRecurring(task);
  const dueAt: Date | null = restoreNull ? null : completion.occurrenceAt;
  let startAt = task.startAt;
  let reminderAt = task.reminderAt;
  if (!restoreNull && task.dueAt) {
    const delta = completion.occurrenceAt.getTime() - task.dueAt.getTime();
    startAt = shiftBy(task.startAt, delta);
    reminderAt = shiftBy(task.reminderAt, delta);
  }

  const user = await getUserEntity(userId);
  await getDb().transaction(async (tx) => {
    await markAgentSchedule(tx, userId, 'outcome.cluster', { now });
    const [current] = await tx
      .select({ undone: tasks.undoneOperationIds })
      .from(tasks)
      .where(and(eq(tasks.id, task.id), eq(tasks.userId, userId), isNull(tasks.deletedAt)))
      .for('update');
    if (!current) throw AppError.of(404, 'TASK_NOT_FOUND');
    if (current.undone?.includes(completion.id)) return;
    const [latest] = await tx
      .select({ id: taskCompletions.id })
      .from(taskCompletions)
      .where(eq(taskCompletions.taskId, task.id))
      .orderBy(desc(taskCompletions.completedAt), desc(taskCompletions.id))
      .limit(1);
    if (!latest || latest.id !== completion.id) throw AppError.of(409, 'COMPLETION_NOT_LATEST');
    await tx.delete(taskCompletions).where(eq(taskCompletions.id, completion.id));
    await tx
      .update(tasks)
      .set({
        // Only keyed writes use UUIDv8. Legacy random IDs have no replay key.
        ...(completion.id[14] === '8'
          ? { undoneOperationIds: sql`array_append(${tasks.undoneOperationIds}, ${completion.id}::uuid)` }
          : {}),
        status: 'todo',
        completedAt: null,
        dueAt,
        startAt,
        reminderAt,
        updatedAt: now,
      })
      .where(eq(tasks.id, task.id));
    await syncTaskNotifications(
      {
        ...task,
        status: 'todo',
        dueAt,
        reminderAt,
      },
      user,
      now,
      tx,
    );
    if (task.outcomeId) await enqueueOutcomeRefresh(tx, userId, task.outcomeId, now);
    if (task.habitId) {
      const [habit] = await tx
        .select({ outcomeId: habits.outcomeId })
        .from(habits)
        .where(eq(habits.id, task.habitId))
        .limit(1);
      if (habit?.outcomeId) await enqueueOutcomeRefresh(tx, userId, habit.outcomeId, now);
    }
    await syncContinuityOnTaskUncomplete(tx, userId, task, now);
  });
  const restored = await getOwnedTaskOr404(userId, id);
  fireIndexTask(restored);
  return dtoOf(restored);
}

export async function reorderTasks(userId: string, input: ReorderTasksInput): Promise<void> {
  await getOwnedListOr404(userId, input.listId);
  const parentId = input.parentId ?? null;
  const rows = await getDb()
    .select()
    .from(tasks)
    .where(
      and(
        eq(tasks.userId, userId),
        eq(tasks.listId, input.listId),
        parentId === null ? isNull(tasks.parentId) : eq(tasks.parentId, parentId),
        isNull(tasks.deletedAt),
      ),
    );
  const sibling = new Set(rows.map((r) => r.id));
  for (const id of input.orderedIds) {
    if (!sibling.has(id)) throw AppError.of(404, 'TASK_NOT_FOUND');
  }
  const now = new Date();
  await getDb().transaction(async (tx) => {
    await markAgentSchedule(tx, userId, 'outcome.cluster', { now });
    for (let i = 0; i < input.orderedIds.length; i += 1) {
      const id = input.orderedIds[i];
      if (id === undefined) continue;
      await tx
        .update(tasks)
        .set({ sortOrder: (i + 1) * SORT_GAP, updatedAt: now })
        .where(eq(tasks.id, id));
    }
  });
}

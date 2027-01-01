import { randomUUID } from 'node:crypto';
import {
  planDeviceCalendarSync,
  type DeviceCalendarSyncInput,
  type DeviceCalendarSyncResult,
} from '@vital/dto';
import { and, eq, gte, inArray, isNotNull, lt, or } from 'drizzle-orm';
import { getDb } from '../db/index.js';
import { lists, tasks, users, type NewTask, type TaskRow } from '../db/schema.js';
import { AppError } from '../errors.js';
import { inboxListValues, SORT_GAP } from '../lists/lists.service.js';
import { syncTaskNotifications } from '../notifications/outbox.js';
import { publishInvalidation } from '../sync/sync.hub.js';
import { nextSortOrder } from './sort-order.js';
import { fireIndexTask, fireRemoveTaskIndex } from './tasks.shared.js';

function calendarEndDate(event: { start: string; end?: string | null | undefined }): Date | null {
  if (!event.end) return null;
  const startMs = new Date(event.start).getTime();
  const endMs = new Date(event.end).getTime();
  if (!Number.isFinite(endMs) || endMs <= startMs) return null;
  return new Date(endMs);
}

function notifyOf(row: TaskRow, deletedAt: Date | null) {
  return {
    id: row.id,
    userId: row.userId,
    listId: row.listId,
    title: row.title,
    status: row.status,
    dueAt: row.dueAt,
    reminderMode: row.reminderMode,
    reminderOffsetMinutes: row.reminderOffsetMinutes,
    reminderAt: row.reminderAt,
    isAllDay: row.isAllDay,
    timezone: row.timezone,
    deletedAt,
    habitId: row.habitId,
    habitSeq: row.habitSeq,
    habitKey: row.habitKey,
    createdAt: row.createdAt,
  };
}

/**
 * Mirror one device calendar into inbox tasks.
 * The calendar wins for title and time. Status, notes, and list stay as the user left them.
 * Deleting the task in Vital keeps the key so the same event is not added again.
 */
export async function syncDeviceCalendar(
  userId: string,
  input: DeviceCalendarSyncInput,
  now = new Date(),
): Promise<DeviceCalendarSyncResult> {
  const touched: TaskRow[] = [];
  const removed: string[] = [];

  const result = await getDb().transaction(async (tx) => {
    // A first sync has no task rows to lock. Serialize on the owner before
    // reading the snapshot, including across devices that mirror one event.
    const [user] = await tx.select().from(users).where(eq(users.id, userId)).for('no key update');
    if (!user) throw AppError.of(404, 'NOT_FOUND');

    // Include events that moved into this window and previously dismissed
    // keys. Only lock rows the planner can match, update or remove.
    const existing = await tx
      .select()
      .from(tasks)
      .where(
        and(
          eq(tasks.userId, userId),
          isNotNull(tasks.calendarKey),
          or(
            inArray(
              tasks.calendarKey,
              input.events.map((event) => event.key),
            ),
            and(
              gte(tasks.startAt, new Date(input.windowStart)),
              lt(tasks.startAt, new Date(input.windowEnd)),
            ),
          ),
        ),
      )
      .orderBy(tasks.id)
      .for('no key update');
    const plan = planDeviceCalendarSync(
      input,
      existing.flatMap((row) =>
        row.calendarKey === null
          ? []
          : [
              {
                id: row.id,
                calendarKey: row.calendarKey,
                calendarInstallationIds: row.calendarInstallationIds,
                title: row.title,
                startAt: row.startAt?.toISOString() ?? null,
                dueAt: row.dueAt?.toISOString() ?? null,
                calendarEndAt: row.calendarEndAt?.toISOString() ?? null,
                isAllDay: row.isAllDay,
                status: row.status,
                deletedAt: row.deletedAt?.toISOString() ?? null,
              },
            ],
      ),
    );
    const byId = new Map(existing.map((row) => [row.id, row]));
    if (plan.create.length > 0) {
      const [home] = await tx
        .select()
        .from(lists)
        .where(and(eq(lists.userId, userId), eq(lists.kind, 'inbox')))
        .limit(1);
      const inbox = home ?? inboxListValues(userId, now);
      if (!home) await tx.insert(lists).values(inbox);
      let sortOrder = await nextSortOrder(inbox.id, null, tx);
      for (const event of plan.create) {
        const when = new Date(event.start);
        const row: NewTask = {
          id: randomUUID(),
          userId,
          listId: inbox.id,
          parentId: null,
          outcomeId: null,
          estimateMinutes: null,
          title: event.title,
          notesMd: '',
          status: 'todo',
          priority: 3,
          pinned: false,
          dueAt: when,
          startAt: when,
          reminderMode: null,
          reminderOffsetMinutes: null,
          reminderAt: null,
          isAllDay: event.allDay,
          timezone: user.timezone,
          calendarEndAt: calendarEndDate(event),
          recurrenceRrule: null,
          recurrenceKind: null,
          recurrenceDtstart: null,
          completedAt: null,
          sortOrder,
          deletedAt: null,
          calendarKey: event.key,
          calendarInstallationIds: input.source === 'mac-native' && input.installationId ? [input.installationId] : null,
          createdAt: now,
          updatedAt: now,
        };
        sortOrder += SORT_GAP;
        const [created] = await tx.insert(tasks).values(row).returning();
        if (!created) throw AppError.of(500, 'INTERNAL_ERROR');
        await syncTaskNotifications(notifyOf(created, null), user, now, tx);
        touched.push(created);
      }
    }
    for (const binding of plan.bindings ?? []) {
      // The planner can only bind rows selected and locked for this user above.
      if (!byId.has(binding.id)) throw AppError.of(404, 'TASK_NOT_FOUND');
      await tx
        .update(tasks)
        .set({ calendarInstallationIds: binding.installationIds })
        .where(and(eq(tasks.id, binding.id), eq(tasks.userId, userId)));
    }
    for (const change of plan.update) {
      const current = byId.get(change.id);
      if (!current) throw AppError.of(404, 'TASK_NOT_FOUND');
      const when = new Date(change.event.start);
      const [saved] = await tx
        .update(tasks)
        .set({
          title: change.event.title,
          startAt: when,
          dueAt: when,
          calendarEndAt: calendarEndDate(change.event),
          isAllDay: change.event.allDay,
          timezone: user.timezone,
          updatedAt: new Date(Math.max(now.getTime(), current.updatedAt.getTime() + 1)),
        })
        .where(and(eq(tasks.id, change.id), eq(tasks.userId, userId)))
        .returning();
      if (!saved) throw AppError.of(404, 'TASK_NOT_FOUND');
      await syncTaskNotifications(notifyOf(saved, saved.deletedAt), user, now, tx);
      touched.push(saved);
    }
    for (const id of plan.remove) {
      const current = byId.get(id);
      if (!current) throw AppError.of(404, 'TASK_NOT_FOUND');
      const [deleted] = await tx
        .update(tasks)
        .set({
          deletedAt: now,
          calendarKey: null,
          calendarInstallationIds: null,
          updatedAt: new Date(Math.max(now.getTime(), current.updatedAt.getTime() + 1)),
        })
        .where(and(eq(tasks.id, id), eq(tasks.userId, userId)))
        .returning();
      if (!deleted) throw AppError.of(404, 'TASK_NOT_FOUND');
      await syncTaskNotifications(notifyOf(deleted, now), user, now, tx);
      removed.push(id);
    }
    return {
      created: plan.create.length,
      updated: touched.length - plan.create.length,
      removed: removed.length,
    };
  });

  for (const row of touched) fireIndexTask(row);
  for (const id of removed) fireRemoveTaskIndex(id);
  if (result.created + result.updated + result.removed > 0) publishInvalidation(userId);
  return result;
}

/* eslint-disable @typescript-eslint/no-non-null-assertion -- test row assertions */
import { DateTime } from 'luxon';
import { and, eq } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { processDueAgentJobs } from '../src/agent/jobs.js';
import { buildFastify } from '../src/app.js';
import { getDb } from '../src/db/index.js';
import { agentJobs, notificationOutbox, tasks, users } from '../src/db/schema.js';
import {
  dispatchOne,
  healTaskNotifications,
  processDueNotifications,
} from '../src/notifications/dispatch.js';
import { syncTaskNotifications } from '../src/notifications/outbox.js';
import { resetDb } from './helpers/db.js';
import { injectJson } from './helpers/http.js';
import { inboxId, registerUser } from './helpers/session.js';

let app: FastifyInstance;

beforeAll(async () => {
  app = await buildFastify();
});

beforeEach(resetDb);

afterAll(async () => {
  await app.close();
});

function shanghaiDate(isoDate: string): string {
  return DateTime.fromISO(isoDate, { zone: 'Asia/Shanghai' }).startOf('day').toUTC().toISO() ?? '';
}

describe('tasks', () => {
  it('deduplicates retries and concurrent creation by user and operation key', async () => {
    const alice = await registerUser(app);
    const bob = await registerUser(app, 'bob');
    const listId = await inboxId(app, alice.token);
    const headers = { 'idempotency-key': 'a'.repeat(64) };
    const create = (token: string, listId: string) =>
      injectJson(app, {
        method: 'POST',
        url: '/api/v1/tasks',
        headers,
        token,
        payload: { title: '一次新建', listId },
      });
    const [a, b] = await Promise.all([create(alice.token, listId), create(alice.token, listId)]);
    expect(a.statusCode).toBe(201);
    expect(b.statusCode).toBe(201);
    expect(b.json().id).toBe(a.json().id);
    expect((await create(alice.token, listId)).json().id).toBe(a.json().id);
    expect((await create(bob.token, listId)).statusCode).toBe(404);
    const other = await create(bob.token, await inboxId(app, bob.token));
    expect(other.statusCode).toBe(201);
    expect(other.json().id).not.toBe(a.json().id);
    const rows = await getDb().select().from(tasks).where(and(eq(tasks.userId, alice.id), eq(tasks.title, '一次新建')));
    expect(rows).toHaveLength(1);

    const url = '/api/v1/tasks/' + String(a.json().id);
    const complete = () => injectJson(app, {
      method: 'POST', url: url + '/complete', token: alice.token, headers, payload: {},
    });
    const completed = await complete();
    expect(completed.statusCode).toBe(200);
    expect((await complete()).json().undo).toEqual(completed.json().undo);
    const undo = (completionId: string) => injectJson(app, {
      method: 'POST', url: url + '/uncomplete', token: alice.token, payload: { completionId },
    });
    const first = String(completed.json().undo.completionId);
    const undos = await Promise.all([undo(first), undo(first)]);
    expect(undos.map((r) => r.statusCode)).toEqual([200, 200]);
    const later = await injectJson(app, {
      method: 'POST', url: url + '/complete', token: alice.token,
      headers: { 'idempotency-key': 'b'.repeat(64) }, payload: {},
    });
    const second = String(later.json().undo.completionId);
    expect(second).not.toBe(first);
    expect((await undo(second)).statusCode).toBe(200);
    expect((await complete()).json().task.status).toBe('todo');
    const [after] = await getDb().select().from(tasks).where(eq(tasks.id, String(a.json().id)));
    expect(after?.undoneOperationIds).toEqual([first, second]);
    await injectJson(app, { method: 'DELETE', url, token: alice.token });
    expect((await create(alice.token, listId)).statusCode).toBe(404);
  });

  it('accepts one concurrent autosave per version and preserves the winning task', async () => {
    const alice = await registerUser(app);
    const bob = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { listId: await inboxId(app, alice.token), title: '开始编辑' },
    });
    const url = '/api/v1/tasks/' + String(created.json().id);
    const expectedUpdatedAt = created.json().updatedAt as string;
    const patch = (notes: string) => injectJson(app, {
      method: 'PATCH', url, token: alice.token, payload: { expectedUpdatedAt, notes },
    });
    const pair = await Promise.all([patch('手机'), patch('平板')]);
    expect(pair.map(r => r.statusCode).sort()).toEqual([200, 409]);
    expect(pair.find(r => r.statusCode === 409)!.json().error.code).toBe('TASK_VERSION_CONFLICT');
    const winner = pair.find(r => r.statusCode === 200)!.json();
    expect(winner.updatedAt).not.toBe(expectedUpdatedAt);
    expect((await patch('延迟到达')).statusCode).toBe(409);
    const other = await injectJson(app, {
      method: 'PATCH', url, token: bob.token, payload: { expectedUpdatedAt, title: '不可写' },
    });
    expect(other.statusCode).toBe(404);
    const legacy = await injectJson(app, {
      method: 'PATCH', url, token: alice.token, payload: { title: '继续编辑' },
    });
    expect(legacy.statusCode).toBe(200);
    expect(legacy.json().notes).toBe(winner.notes);
    expect(legacy.json().title).toBe('继续编辑');
  });

  it('advances the row version on simultaneous writes from clients without a version', async () => {
    const alice = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { listId: await inboxId(app, alice.token), title: '旧版设备' },
    });
    const id = String(created.json().id);
    const base = Date.now() + 60_000;
    await getDb().update(tasks).set({ updatedAt: new Date(base) }).where(eq(tasks.id, id));
    const patch = (notes: string) => injectJson(app, {
      method: 'PATCH', url: '/api/v1/tasks/' + id, token: alice.token, payload: { notes },
    });
    const results = await Promise.all([patch('手机'), patch('平板')]);
    expect(results.map(r => r.statusCode)).toEqual([200, 200]);
    expect(results.map(r => Date.parse(r.json().updatedAt)).sort()).toEqual([base + 1, base + 2]);
    const [last] = await getDb().select().from(tasks).where(eq(tasks.id, id));
    expect(last!.updatedAt.getTime()).toBe(base + 2);
  });

  it('Today includes overdue open tasks', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const yesterday = DateTime.now().setZone('Asia/Shanghai').minus({ days: 1 }).toISODate();
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: {
        title: 'Overdue',
        listId: inbox,
        dueAt: shanghaiDate(yesterday ?? '2026-01-01'),
        isAllDay: true,
      },
    });
    expect(created.statusCode).toBe(201);
    const today = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/tasks?listId=smart:today',
      token: alice.token,
    });
    expect(today.statusCode).toBe(200);
    const ids = (today.json().items as { id: string }[]).map((t) => t.id);
    expect(ids).toContain(created.json().id);
  });

  it('smart:today uses local day bounds so 00:30 UTC+8 is today and 23:30 previous local day is overdue', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const tz = 'Asia/Shanghai';
    const now = DateTime.now().setZone(tz);
    const todayStart = now.startOf('day');
    const today0030 = todayStart.plus({ minutes: 30 }).toISO()!;
    const yesterday2330 = todayStart.minus({ minutes: 30 }).toISO()!;
    const tomorrow0030 = todayStart.plus({ days: 1, minutes: 30 }).toISO()!;

    const early = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'today 00:30', listId: inbox, dueAt: today0030, timezone: tz },
    });
    const overdue = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'yesterday 23:30', listId: inbox, dueAt: yesterday2330, timezone: tz },
    });
    const tomorrow = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'tomorrow 00:30', listId: inbox, dueAt: tomorrow0030, timezone: tz },
    });
    expect(early.statusCode).toBe(201);
    expect(overdue.statusCode).toBe(201);
    expect(tomorrow.statusCode).toBe(201);

    const today = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/tasks?listId=smart:today',
      token: alice.token,
    });
    const ids = (today.json().items as { id: string }[]).map((t) => t.id);
    expect(ids).toContain(early.json().id);
    expect(ids).toContain(overdue.json().id);
    expect(ids).not.toContain(tomorrow.json().id);

    const upcoming = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/tasks?listId=smart:upcoming',
      token: alice.token,
    });
    const upcomingIds = (upcoming.json().items as { id: string }[]).map((t) => t.id);
    expect(upcomingIds).toContain(early.json().id);
    expect(upcomingIds).toContain(tomorrow.json().id);
    expect(upcomingIds).not.toContain(overdue.json().id);
    const future = await injectJson(app, {
      method: 'GET', url: '/api/v1/tasks?listId=smart:upcoming&scope=afterToday', token: alice.token,
    });
    expect(future.statusCode).toBe(200);
    expect(future.json().items.map((item: { id: string }) => item.id)).toEqual([tomorrow.json().id]);
  });

  it('uncomplete undated non-recurring restores due_at null', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'Someday maybe', listId: inbox },
    });
    expect(created.json().dueAt).toBeNull();
    const done = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/tasks/${created.json().id}/complete`,
      token: alice.token,
      payload: {},
    });
    expect(done.statusCode).toBe(200);
    expect(done.json().undo.completionId).toBeTruthy();
    expect(done.json().task.status).toBe('done');
    expect(done.json().task.completionId).toBe(done.json().undo.completionId);
    const listed = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/tasks?listId=smart:done',
      token: alice.token,
    });
    const listedTask = (listed.json().items as { id: string; completionId: string | null }[]).find(
      (item) => item.id === created.json().id,
    );
    expect(listedTask?.completionId).toBe(done.json().undo.completionId);
    const completedToday = await injectJson(app, {
      method: 'GET', url: '/api/v1/tasks?listId=smart:done&scope=completedToday', token: alice.token,
    });
    expect(completedToday.statusCode).toBe(200);
    expect(completedToday.json().items[0]?.id).toBe(created.json().id);
    const undone = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/tasks/${created.json().id}/uncomplete`,
      token: alice.token,
      payload: { completionId: done.json().undo.completionId },
    });
    expect(undone.statusCode).toBe(200);
    expect(undone.json().dueAt).toBeNull();
    expect(undone.json().status).toBe('todo');
    expect(undone.json().completionId).toBeNull();
  });

  it('complete without dueAt still returns completionId', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'No date', listId: inbox },
    });
    const done = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/tasks/${created.json().id}/complete`,
      token: alice.token,
      payload: {},
    });
    expect(typeof done.json().undo.completionId).toBe('string');
    expect(done.json().undo.completionId.length).toBeGreaterThan(0);
  });

  it('restore parent brings back cascaded children', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const parent = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'Parent', listId: inbox },
    });
    const child = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'Child', listId: inbox, parentId: parent.json().id },
    });
    expect(child.statusCode).toBe(201);
    const del = await injectJson(app, {
      method: 'DELETE',
      url: `/api/v1/tasks/${parent.json().id}`,
      token: alice.token,
    });
    expect(del.statusCode).toBe(204);
    const missing = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/tasks/${child.json().id}`,
      token: alice.token,
    });
    expect(missing.statusCode).toBe(404);
    const restored = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/tasks/${parent.json().id}/restore`,
      token: alice.token,
      payload: {},
    });
    expect(restored.statusCode).toBe(200);
    const childBack = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/tasks/${child.json().id}`,
      token: alice.token,
    });
    expect(childBack.statusCode).toBe(200);
    expect(childBack.json().deletedAt).toBeNull();
  });

  it('subtasks inherit list_id; parent move moves children; child listId rejected', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const other = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/lists',
      token: alice.token,
      payload: { name: 'Other' },
    });
    const parent = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'P', listId: inbox },
    });
    const child = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'C', listId: inbox, parentId: parent.json().id },
    });
    expect(child.json().listId).toBe(inbox);
    const moved = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/tasks/${parent.json().id}`,
      token: alice.token,
      payload: { listId: other.json().id },
    });
    expect(moved.statusCode).toBe(200);
    expect(moved.json().listId).toBe(other.json().id);
    const childAfter = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/tasks/${child.json().id}`,
      token: alice.token,
    });
    expect(childAfter.json().listId).toBe(other.json().id);
    const reject = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/tasks/${child.json().id}`,
      token: alice.token,
      payload: { listId: inbox },
    });
    expect(reject.statusCode).toBe(400);
  });

  it('persists pinned on roots and rejects pinning a subtask', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'Pin me', listId: inbox, pinned: true },
    });
    expect(created.statusCode).toBe(201);
    expect(created.json().pinned).toBe(true);
    const cleared = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/tasks/${created.json().id}`,
      token: alice.token,
      payload: { pinned: false },
    });
    expect(cleared.json().pinned).toBe(false);
    const pinned = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/tasks/${created.json().id}`,
      token: alice.token,
      payload: { pinned: true },
    });
    expect(pinned.statusCode).toBe(200);
    expect(pinned.json().pinned).toBe(true);
    const listed = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/tasks?listId=${inbox}`,
      token: alice.token,
    });
    expect(
      (listed.json().items as { id: string; pinned: boolean }[]).find(
        (task) => task.id === created.json().id,
      )?.pinned,
    ).toBe(true);
    const child = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'Child', listId: inbox, parentId: created.json().id, pinned: true },
    });
    expect(child.statusCode).toBe(400);
    const sub = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'Child', listId: inbox, parentId: created.json().id },
    });
    expect(sub.statusCode).toBe(201);
    const pinChild = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/tasks/${sub.json().id}`,
      token: alice.token,
      payload: { pinned: true },
    });
    expect(pinChild.statusCode).toBe(400);
  });

  it('dueYmd is all-day in the account timezone', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '那天', listId: inbox, dueYmd: '2026-09-21' },
    });
    expect(created.statusCode).toBe(201);
    expect(created.json().isAllDay).toBe(true);
    expect(created.json().dueAt).toBe(shanghaiDate('2026-09-21'));
    const both = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: {
        title: '冲突',
        listId: inbox,
        dueYmd: '2026-09-21',
        dueAt: shanghaiDate('2026-09-21'),
      },
    });
    expect(both.statusCode).toBe(400);
  });

  it('a title patch does not roll back a due date written at the same time', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: {
        title: '重叠',
        listId: inbox,
        dueAt: shanghaiDate('2026-09-20'),
        isAllDay: true,
        notes: '原备注',
      },
    });
    expect(created.statusCode).toBe(201);
    const id = created.json().id as string;
    const later = shanghaiDate('2026-09-28');
    const [titleRes, dueRes] = await Promise.all([
      injectJson(app, {
        method: 'PATCH',
        url: `/api/v1/tasks/${id}`,
        token: alice.token,
        payload: { title: '改标题', notes: '新备注' },
      }),
      injectJson(app, {
        method: 'PATCH',
        url: `/api/v1/tasks/${id}`,
        token: alice.token,
        payload: { dueAt: later, isAllDay: true },
      }),
    ]);
    expect(titleRes.statusCode).toBe(200);
    expect(dueRes.statusCode).toBe(200);
    const got = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/tasks/${id}`,
      token: alice.token,
    });
    expect(got.statusCode).toBe(200);
    expect(got.json().title).toBe('改标题');
    expect(got.json().notes).toBe('新备注');
    expect(got.json().dueAt).toBe(later);
    expect(got.json().isAllDay).toBe(true);
  });

  it('undated tasks land in the someday list and recurrence requires dueAt', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'Later', listId: inbox },
    });
    expect(created.statusCode).toBe(201);
    const listed = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/tasks?listId=smart:someday',
      token: alice.token,
    });
    expect(listed.json().items.map((task: { id: string }) => task.id)).toContain(created.json().id);
    const inInbox = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/tasks?listId=smart:inbox',
      token: alice.token,
    });
    expect(inInbox.json().items.map((task: { id: string }) => task.id)).toContain(created.json().id);
    const noDue = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'Repeat', listId: inbox, recurrence: 'FREQ=DAILY' },
    });
    expect(noDue.statusCode).toBe(400);
    expect(noDue.json().error.code).toBe('RRULE_DUE_REQUIRED');
  });

  it('undated tasks from other lists also appear in the inbox smart list', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const project = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/lists',
      token: alice.token,
      payload: { name: '项目' },
    });
    const projectId = project.json().id as string;
    const undated = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '没日期', listId: projectId },
    });
    const dated = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: {
        title: '有日期',
        listId: projectId,
        dueAt: shanghaiDate('2026-09-08'),
        isAllDay: true,
      },
    });
    const captured = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '收集箱里的', listId: inbox },
    });
    expect(undated.statusCode).toBe(201);
    expect(dated.statusCode).toBe(201);
    expect(captured.statusCode).toBe(201);

    const listed = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/tasks?listId=smart:inbox',
      token: alice.token,
    });
    const ids = listed.json().items.map((task: { id: string }) => task.id);
    expect(ids).toContain(undated.json().id);
    expect(ids).toContain(captured.json().id);
    expect(ids).not.toContain(dated.json().id);

    const counts = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/tasks/counts',
      token: alice.token,
    });
    expect(counts.json().counts['smart:inbox']).toBe(2);
    expect(counts.json().counts['smart:someday']).toBe(2);
    expect(counts.json().counts[projectId]).toBe(2);
  });

  it('persists semantic reminders and fixed recurrence', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: {
        title: '发送周报',
        listId: inbox,
        dueAt: '2026-09-08T09:00:00+08:00',
        reminderMode: 'offset',
        reminderOffsetMinutes: 15,
        recurrenceKind: 'legal_workdays',
      },
    });
    expect(created.statusCode).toBe(201);
    expect(created.json()).toMatchObject({
      reminderMode: 'offset',
      reminderOffsetMinutes: 15,
      reminderAt: null,
      recurrenceKind: 'legal_workdays',
      recurrence: null,
    });
  });

  it('accepts on-time and offset reminders on all-day dated tasks', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const dueAt = shanghaiDate('2026-09-08');
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: {
        title: '全天截止',
        listId: inbox,
        dueAt,
        isAllDay: true,
        reminderMode: 'due',
      },
    });
    expect(created.statusCode).toBe(201);
    expect(created.json()).toMatchObject({ isAllDay: true, reminderMode: 'due' });
    const patched = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/tasks/${created.json().id as string}`,
      token: alice.token,
      payload: { reminderMode: 'offset', reminderOffsetMinutes: 1440 },
    });
    expect(patched.statusCode).toBe(200);
    expect(patched.json()).toMatchObject({
      reminderMode: 'offset',
      reminderOffsetMinutes: 1440,
    });
  });

  it('counts open tasks per list and smart list', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const yesterday = DateTime.now().setZone('Asia/Shanghai').minus({ days: 1 }).toISODate();
    await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'Plain', listId: inbox },
    });
    await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: {
        title: 'Overdue',
        listId: inbox,
        dueAt: shanghaiDate(yesterday ?? '2026-01-01'),
        isAllDay: true,
      },
    });
    const done = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'Finished', listId: inbox },
    });
    await injectJson(app, {
      method: 'POST',
      url: `/api/v1/tasks/${done.json().id as string}/complete`,
      token: alice.token,
      payload: {},
    });
    const res = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/tasks/counts',
      token: alice.token,
    });
    expect(res.statusCode).toBe(200);
    const counts = res.json().counts as Record<string, number>;
    expect(counts[inbox]).toBe(2);
    expect(counts['smart:inbox']).toBe(2);
    expect(counts['smart:today']).toBe(1);
  });

  it('listing a parent list includes tasks from child lists', async () => {
    const alice = await registerUser(app);
    const parent = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/lists',
      token: alice.token,
      payload: { name: '父' },
    });
    const child = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/lists',
      token: alice.token,
      payload: { name: '子', parentId: parent.json().id },
    });
    await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '父任务', listId: parent.json().id },
    });
    await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '子任务', listId: child.json().id },
    });
    const res = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/tasks?listId=${parent.json().id}`,
      token: alice.token,
    });
    expect(res.statusCode).toBe(200);
    const titles = (res.json().items as { title: string }[]).map((item) => item.title);
    expect(titles).toEqual(expect.arrayContaining(['父任务', '子任务']));
    const childOnly = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/tasks?listId=${child.json().id}`,
      token: alice.token,
    });
    expect((childOnly.json().items as { title: string }[]).map((item) => item.title)).toEqual([
      '子任务',
    ]);
  });
});

describe('tasks agent triggers', () => {
  it('pushing dueAt forward increments defer_count (other edits do not); 3rd defer enqueues task.decompose once', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: {
        title: '写年度总结',
        listId: inbox,
        dueAt: shanghaiDate('2026-10-01'),
        isAllDay: true,
      },
    });
    expect(created.statusCode).toBe(201);
    const taskId = created.json().id as string;
    expect(created.json().deferCount).toBe(0);

    const pushDue = async (date: string) =>
      injectJson(app, {
        method: 'PATCH',
        url: `/api/v1/tasks/${taskId}`,
        token: alice.token,
        payload: { dueAt: shanghaiDate(date) },
      });

    expect((await pushDue('2026-10-02')).json().deferCount).toBe(1);

    // A non-due edit must not bump defer_count.
    const renamed = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/tasks/${taskId}`,
      token: alice.token,
      payload: { title: '写年度总结（草稿）' },
    });
    expect(renamed.json().deferCount).toBe(1);

    expect((await pushDue('2026-10-03')).json().deferCount).toBe(2);
    expect((await pushDue('2026-10-04')).json().deferCount).toBe(3);

    const decomposeJobs = async () =>
      getDb()
        .select()
        .from(agentJobs)
        .where(and(eq(agentJobs.userId, alice.id), eq(agentJobs.jobType, 'task.decompose')));

    let jobs = await decomposeJobs();
    expect(jobs).toHaveLength(1);
    expect(jobs[0]!.payload).toMatchObject({ taskId });
    expect(jobs[0]!.status).toBe('pending');

    // A 4th defer while the proposal is pending must not enqueue a duplicate.
    expect((await pushDue('2026-10-05')).json().deferCount).toBe(4);
    jobs = await decomposeJobs();
    expect(jobs).toHaveLength(1);
  });

  it('assigning outcomeId on create enqueues an outcome.refresh job', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const outcome = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/outcomes',
      token: alice.token,
      payload: { name: '健身' },
    });
    expect(outcome.statusCode).toBe(200);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '跑步 5 公里', listId: inbox, outcomeId: outcome.json().id },
    });
    expect(created.statusCode).toBe(201);
    const jobs = await getDb()
      .select()
      .from(agentJobs)
      .where(and(eq(agentJobs.userId, alice.id), eq(agentJobs.jobType, 'outcome.refresh')));
    expect(jobs).toHaveLength(1);
    expect(jobs[0]!.payload).toMatchObject({ outcomeId: outcome.json().id });
  });

  // Regression: csi acceptance (v1.3) saw create→immediate DELETE return
  // 500 INTERNAL_ERROR with the tx rolled back; retry 6-15s later gave 204.
  it('delete immediately after create returns 204 and soft-deletes', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'quick delete', listId: inbox },
    });
    expect(created.statusCode).toBe(201);
    const id = created.json().id as string;
    const del = await injectJson(app, {
      method: 'DELETE',
      url: `/api/v1/tasks/${id}`,
      token: alice.token,
    });
    expect(del.statusCode).toBe(204);
    const got = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/tasks/${id}`,
      token: alice.token,
    });
    expect(got.statusCode).toBe(404);
  });

  // Same flow while the worker passes run concurrently (outbox dispatch,
  // healer, agent jobs) — the delete must not 500 on their interaction.
  it('delete of a just-created due task concurrent with worker ticks returns 204', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const dueAt = new Date(Date.now() - 60_000).toISOString(); // already claimable
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'due now', listId: inbox, dueAt },
    });
    expect(created.statusCode).toBe(201);
    const id = created.json().id as string;
    const [del] = await Promise.all([
      injectJson(app, { method: 'DELETE', url: `/api/v1/tasks/${id}`, token: alice.token }),
      processDueNotifications(),
      processDueAgentJobs(),
      healTaskNotifications(),
    ]);
    expect(del.statusCode).toBe(204);
    const got = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/tasks/${id}`,
      token: alice.token,
    });
    expect(got.statusCode).toBe(404);
    // Any outbox row for the deleted task must not stay live.
    const rows = await getDb()
      .select()
      .from(notificationOutbox)
      .where(eq(notificationOutbox.entityId, id));
    for (const row of rows) {
      expect(['cancelled', 'sent', 'failed']).toContain(row.status);
    }
  });

  it('does not revive a notification cancelled while a worker still holds the task', async () => {
    const alice = await registerUser(app);
    const inbox = await inboxId(app, alice.token);
    const dueAt = new Date(Date.now() - 60_000).toISOString();
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: 'due now', listId: inbox, dueAt },
    });
    expect(created.statusCode).toBe(201);
    const id = created.json().id as string;
    const [task] = await getDb().select().from(tasks).where(eq(tasks.id, id));
    const [user] = await getDb().select().from(users).where(eq(users.id, alice.id));
    const [job] = await getDb()
      .select()
      .from(notificationOutbox)
      .where(eq(notificationOutbox.entityId, id));
    expect(task).toBeDefined();
    expect(user).toBeDefined();
    expect(job?.status).toBe('pending');

    const del = await injectJson(app, {
      method: 'DELETE',
      url: `/api/v1/tasks/${id}`,
      token: alice.token,
    });
    expect(del.statusCode).toBe(204);

    await syncTaskNotifications(task!, user!, new Date());
    await dispatchOne({ ...job!, status: 'sending' }, new Date());

    const rows = await getDb()
      .select()
      .from(notificationOutbox)
      .where(eq(notificationOutbox.entityId, id));
    expect(rows.length).toBeGreaterThan(0);
    for (const row of rows) {
      expect(['cancelled', 'sent', 'failed']).toContain(row.status);
    }
  });
});

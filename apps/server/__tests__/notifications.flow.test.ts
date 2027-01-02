import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { eq } from 'drizzle-orm';
import { buildFastify } from '../src/app.js';
import { db } from '../src/db/index.js';
import { notificationChannels, notificationDeliveries, notificationOutbox } from '../src/db/schema.js';
import { processDueNotifications } from '../src/notifications/dispatch.js';
import * as huawei from '../src/notifications/huawei-push.js';
import { upsertPushDevice } from '../src/notifications/push-devices.service.js';
import { resetDb } from './helpers/db.js';
import { injectJson } from './helpers/http.js';
import { inboxId, registerUser } from './helpers/session.js';

let app: FastifyInstance;

beforeAll(async () => {
  app = await buildFastify();
});

beforeEach(async () => {
  await resetDb();
});

afterEach(() => {
  vi.restoreAllMocks();
});

afterAll(async () => {
  await app.close();
});

describe('notification channels and outbox', () => {
  it('rejects creating, updating, and testing a meow channel', async () => {
    const alice = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/notification-channels',
      token: alice.token,
      payload: { type: 'meow', config: { nickname: 'Ada' } },
    });
    expect(created.statusCode).toBe(400);
    expect(created.json().error.code).toBe('CHANNEL_TYPE_UNSUPPORTED');
    expect(await db.select().from(notificationChannels)).toHaveLength(0);

    const id = randomUUID();
    const now = new Date();
    await db.insert(notificationChannels).values({
      id,
      userId: alice.id,
      type: 'meow',
      enabled: true,
      config: { nickname: 'Ada' },
      createdAt: now,
      updatedAt: now,
    });
    const patched = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/notification-channels/${id}`,
      token: alice.token,
      payload: { enabled: false, config: { nickname: 'Bob' } },
    });
    expect(patched.statusCode).toBe(400);
    expect(patched.json().error.code).toBe('CHANNEL_TYPE_UNSUPPORTED');
    const tested = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/notification-channels/${id}/test`,
      token: alice.token,
    });
    expect(tested.statusCode).toBe(400);
    expect(tested.json().error.code).toBe('CHANNEL_TYPE_UNSUPPORTED');
    const [row] = await db.select().from(notificationChannels);
    expect(row?.enabled).toBe(true);
    expect(row?.config).toEqual({ nickname: 'Ada' });
  });

  it('writes outbox on create, worker delivers to Huawei, complete cancels leftover pending', async () => {
    const alice = await registerUser(app);
    const listId = await inboxId(app, alice.token);
    const now = new Date();
    await db.insert(notificationChannels).values({
      id: randomUUID(),
      userId: alice.id,
      type: 'meow',
      enabled: true,
      config: { nickname: 'Ada' },
      createdAt: now,
      updatedAt: now,
    });
    vi.spyOn(huawei, 'huaweiPushConfigured').mockReturnValue(true);
    const send = vi.spyOn(huawei, 'sendHuaweiPush').mockResolvedValue({ ok: true });
    await upsertPushDevice(alice.id, 'huawei', 'phone-token');

    const dueAt = new Date(Date.now() + 60_000).toISOString();
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '买牛奶', listId, dueAt, isAllDay: false },
    });
    expect(created.statusCode).toBe(201);
    const taskId = created.json().id as string;

    const pending = await db.select().from(notificationOutbox).where(eq(notificationOutbox.entityId, taskId));
    expect(pending).toHaveLength(1);
    expect(pending[0]?.eventType).toBe('task.due');
    expect(pending[0]?.status).toBe('pending');

    await db
      .update(notificationOutbox)
      .set({ scheduledAt: new Date(Date.now() - 1000) })
      .where(eq(notificationOutbox.entityId, taskId));

    const n = await processDueNotifications(new Date());
    expect(n).toBe(1);
    const sent = await db.select().from(notificationOutbox).where(eq(notificationOutbox.entityId, taskId));
    expect(sent[0]?.status).toBe('sent');
    expect(send).toHaveBeenCalledTimes(1);
    expect(send.mock.calls[0]?.[0]).toMatchObject({ title: '任务到期', token: 'phone-token' });
    expect(await db.select().from(notificationDeliveries)).toEqual([]);

    const later = new Date(Date.now() + 3600_000).toISOString();
    const second = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '还书', listId, dueAt: later, isAllDay: false },
    });
    const secondId = second.json().id as string;
    await injectJson(app, {
      method: 'POST',
      url: `/api/v1/tasks/${secondId}/complete`,
      token: alice.token,
    });
    const after = await db
      .select()
      .from(notificationOutbox)
      .where(eq(notificationOutbox.entityId, secondId));
    expect(after[0]?.status).toBe('cancelled');
  });

  it('does not push an all-day today task created after the morning slot', async () => {
    const alice = await registerUser(app);
    const listId = await inboxId(app, alice.token);
    const prefs = await injectJson(app, {
      method: 'PATCH',
      url: '/api/v1/auth/me',
      token: alice.token,
      payload: { notifications: { allDayNotifyTime: '00:00' } },
    });
    expect(prefs.statusCode).toBe(200);

    const dueYmd = new Intl.DateTimeFormat('en-CA', {
      timeZone: 'Asia/Shanghai',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).format(new Date());
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '下午才记的事', listId, dueYmd },
    });
    expect(created.statusCode).toBe(201);

    const rows = await db
      .select()
      .from(notificationOutbox)
      .where(eq(notificationOutbox.entityId, created.json().id as string));
    expect(rows).toHaveLength(0);
  });

  it('PATCH /auth/me stores notification prefs', async () => {
    const alice = await registerUser(app);
    const me = await injectJson(app, {
      method: 'PATCH',
      url: '/api/v1/auth/me',
      token: alice.token,
      payload: {
        notifications: {
          taskRemind: false,
          quietHoursStart: '23:00',
          quietHoursEnd: '08:00',
          allDayNotifyTime: '08:30',
        },
      },
    });
    expect(me.statusCode).toBe(200);
    expect(me.json().notifications).toMatchObject({
      taskRemind: false,
      taskDue: true,
      quietHoursStart: '23:00',
      quietHoursEnd: '08:00',
      allDayNotifyTime: '08:30',
    });
  });

  it('cancels a due notification when no channel or device can receive it', async () => {
    const alice = await registerUser(app);
    const listId = await inboxId(app, alice.token);
    const dueAt = new Date(Date.now() + 60_000).toISOString();
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '无人接收', listId, dueAt, isAllDay: false },
    });
    expect(created.statusCode).toBe(201);
    const taskId = created.json().id as string;
    await db
      .update(notificationOutbox)
      .set({ scheduledAt: new Date(Date.now() - 1000) })
      .where(eq(notificationOutbox.entityId, taskId));

    expect(await processDueNotifications(new Date())).toBe(1);
    const [row] = await db.select().from(notificationOutbox).where(eq(notificationOutbox.entityId, taskId));
    expect(row?.status).toBe('cancelled');
    expect(row?.lastError).toBe('no destination');
  });

  it('cancels an unattempted notification that is already past the missed grace', async () => {
    const alice = await registerUser(app);
    const listId = await inboxId(app, alice.token);
    const dueAt = new Date(Date.now() + 60_000).toISOString();
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tasks',
      token: alice.token,
      payload: { title: '过期提醒', listId, dueAt, isAllDay: false },
    });
    expect(created.statusCode).toBe(201);
    const taskId = created.json().id as string;
    await db
      .update(notificationOutbox)
      .set({ scheduledAt: new Date(Date.now() - 16 * 60_000), attemptCount: 0 })
      .where(eq(notificationOutbox.entityId, taskId));

    expect(await processDueNotifications(new Date())).toBe(1);
    const [row] = await db.select().from(notificationOutbox).where(eq(notificationOutbox.entityId, taskId));
    expect(row?.status).toBe('cancelled');
    expect(row?.lastError).toBe('missed');
  });
});

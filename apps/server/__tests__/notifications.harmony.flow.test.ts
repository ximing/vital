import type { FastifyInstance } from 'fastify';
import { eq } from 'drizzle-orm';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { buildFastify } from '../src/app.js';
import { db } from '../src/db/index.js';
import { notificationOutbox, pushDevices } from '../src/db/schema.js';
import * as harmony from '../src/notifications/harmony-push.js';
import * as android from '../src/notifications/huawei-push.js';
import { deliverHuaweiForJob, upsertPushDevice } from '../src/notifications/push-devices.service.js';
import { resetDb } from './helpers/db.js';
import { injectJson } from './helpers/http.js';
import { inboxId, registerUser } from './helpers/session.js';

let app: FastifyInstance;
beforeAll(async () => { app = await buildFastify(); });
beforeEach(async () => { await resetDb(); });
afterEach(() => { vi.restoreAllMocks(); });
afterAll(async () => { await app.close(); });

describe('HarmonyOS and Android push delivery', () => {
  it('does not acknowledge a device registration when the HarmonyOS channel is disabled', async () => {
    vi.spyOn(harmony, 'harmonyPushConfigured').mockReturnValue(false);
    const user = await registerUser(app);
    const res = await injectJson(app, {
      method: 'POST', url: '/api/v1/push-devices', token: user.token, payload: { provider: 'harmony', token: 'mock' },
    });
    expect(res.statusCode).toBe(503);
    expect(res.json().error.code).toBe('PUSH_UNAVAILABLE');
    expect(await db.select().from(pushDevices)).toHaveLength(0);
  });

  it('registers once per provider, retries only failed devices and isolates other users', async () => {
    vi.spyOn(harmony, 'harmonyPushConfigured').mockReturnValue(true);
    vi.spyOn(android, 'huaweiPushConfigured').mockReturnValue(true);
    const mobile = vi.spyOn(android, 'sendHuaweiPush').mockResolvedValue({ ok: true });
    const native = vi.spyOn(harmony, 'sendHarmonyPush')
      .mockResolvedValueOnce({ ok: false, permanent: false, invalidToken: false, error: 'retry' })
      .mockResolvedValue({ ok: true });
    const user = await registerUser(app);
    const other = await registerUser(app, 'other');
    const [first, second, old] = await Promise.all([
      upsertPushDevice(user.id, 'harmony', 'shared'),
      upsertPushDevice(user.id, 'harmony', 'shared'),
      upsertPushDevice(user.id, 'huawei', 'shared'),
      upsertPushDevice(other.id, 'harmony', 'other'),
    ]);
    expect(first.id).toEqual(second.id);
    expect(first.id).not.toEqual(old.id);
    const task = await injectJson(app, {
      method: 'POST', url: '/api/v1/tasks', token: user.token,
      payload: { title: '取书', listId: await inboxId(app, user.token),
        dueAt: new Date(Date.now() + 60000).toISOString(), isAllDay: false },
    });
    expect(task.statusCode).toBe(201);
    const [job] = await db.select().from(notificationOutbox).where(eq(notificationOutbox.entityId, task.json().id));
    if (!job) throw new Error('Expected a due reminder');
    const copy = { title: '提醒', msg: '取书' };
    const attempt = () => deliverHuaweiForJob(job, new Date(), copy);
    expect(await attempt()).toMatchObject({ allSent: false, retryable: true });
    expect(await attempt()).toMatchObject({ allSent: true, retryable: false });
    expect(await attempt()).toMatchObject({ allSent: true, retryable: false });
    expect(mobile).toHaveBeenCalledTimes(1);
    expect(native).toHaveBeenCalledTimes(2);
    for (const [message] of native.mock.calls) {
      expect(message.token).toBe('shared');
      expect(message.target).toEqual({ kind: 'task', id: task.json().id });
    }
  });
});

import { randomUUID } from 'node:crypto';
import { eq } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { buildFastify } from '../src/app.js';
import { db } from '../src/db/index.js';
import { notificationOutbox, pushDeliveries, pushDevices } from '../src/db/schema.js';
import * as harmony from '../src/notifications/harmony-push.js';
import * as android from '../src/notifications/huawei-push.js';
import {
  deliverHuaweiForJob,
  unregisterPushDevice,
  upsertPushDevice,
} from '../src/notifications/push-devices.service.js';
import { resetDb } from './helpers/db.js';
import { injectJson } from './helpers/http.js';
import { inboxId, registerUser } from './helpers/session.js';

let app: FastifyInstance;
beforeAll(async () => {
  app = await buildFastify();
});
beforeEach(async () => {
  await resetDb();
  vi.spyOn(harmony, 'harmonyPushConfigured').mockReturnValue(true);
  vi.spyOn(android, 'huaweiPushConfigured').mockReturnValue(false);
});
afterEach(() => {
  vi.restoreAllMocks();
});
afterAll(async () => {
  await app.close();
});

async function unbind(token: string, id: string) {
  const response = await injectJson(app, {
    method: 'DELETE',
    url: '/api/v1/push-devices/' + id,
    token,
  });
  expect(response.statusCode).toBe(200);
  expect(response.json()).toEqual({ ok: true });
}

async function reminder(token: string) {
  const task = await injectJson(app, {
    method: 'POST',
    url: '/api/v1/tasks',
    token,
    payload: {
      title: '取书',
      listId: await inboxId(app, token),
      dueAt: new Date(Date.now() + 60_000).toISOString(),
      isAllDay: false,
    },
  });
  expect(task.statusCode).toBe(201);
  const [job] = await db
    .select()
    .from(notificationOutbox)
    .where(eq(notificationOutbox.entityId, task.json().id));
  if (!job) throw new Error('Expected a due reminder');
  return () => deliverHuaweiForJob(job, new Date(), { title: '提醒', msg: '取书' });
}

describe('push device unbinding', () => {
  it('authenticates, validates UUIDs and never reveals a foreign registration', async () => {
    const user = await registerUser(app);
    const other = await registerUser(app, 'other');
    const registration = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/push-devices',
      token: user.token,
      payload: { provider: 'harmony', token: 'test-phone' },
    });
    expect(registration.statusCode).toBe(201);
    const id = registration.json().id as string;
    expect(registration.json()).toEqual({ id, provider: 'harmony' });
    const anonymous = await injectJson(app, {
      method: 'DELETE',
      url: '/api/v1/push-devices/' + id,
    });
    expect(anonymous.statusCode).toBe(401);
    const invalid = await injectJson(app, {
      method: 'DELETE',
      url: '/api/v1/push-devices/not-a-uuid',
      token: user.token,
    });
    expect(invalid.statusCode).toBe(400);
    await unbind(other.token, id);
    await unbind(user.token, randomUUID());
    expect(await db.select().from(pushDevices)).toMatchObject([{ id, token: 'test-phone' }]);

    // Revocation still works if the push channel has since been turned off.
    vi.mocked(harmony.harmonyPushConfigured).mockReturnValue(false);
    await unbind(user.token, id.toUpperCase());
    const [revoked] = await db.select().from(pushDevices);
    if (!revoked) throw new Error('Expected a retained binding');
    expect(revoked.token).toMatch(/^vital:unbound:/);
    expect(revoked.token).not.toContain('test-phone');
    await unbind(user.token, id);
    expect(await db.select().from(pushDevices)).toEqual([revoked]);
    const forged = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/push-devices',
      token: other.token,
      payload: { provider: 'huawei', token: '  ' + revoked.token + '  ' },
    });
    expect(forged.statusCode).toBe(400);
    expect(forged.body).not.toContain('vital:unbound:');
    expect(await db.select().from(pushDevices)).toEqual([revoked]);
  });

  it('preserves receipts on the original owner and suppresses duplicate retries after a transfer', async () => {
    const send = vi.spyOn(harmony, 'sendHarmonyPush').mockResolvedValue({ ok: true });
    const a = await registerUser(app);
    const b = await registerUser(app, 'other');
    const old = await upsertPushDevice(a.id, 'harmony', 'shared-installation');
    const retryA = await reminder(a.token);
    expect(await retryA()).toMatchObject({ allSent: true, skipped: false });
    const receipts = await db.select().from(pushDeliveries);
    expect(receipts).toMatchObject([{ deviceId: old.id, status: 'sent' }]);

    const second = await upsertPushDevice(b.id, 'harmony', 'shared-installation');
    expect(second.id).not.toBe(old.id);
    await unbind(a.token, old.id);
    await unbind(a.token, second.id);
    expect(await retryA()).toMatchObject({ skipped: true });
    expect(await db.select().from(pushDeliveries)).toEqual(receipts);
    expect(await db.select().from(pushDevices).where(eq(pushDevices.id, old.id))).toMatchObject([
      { userId: a.id, token: expect.stringMatching(/^vital:unbound:/) },
    ]);
    const retryB = await reminder(b.token);
    expect(await retryB()).toMatchObject({ allSent: true, skipped: false });

    const third = await upsertPushDevice(a.id, 'harmony', 'shared-installation');
    expect(third.id).not.toBe(old.id);
    await unbind(a.token, old.id);
    await unbind(b.token, second.id);
    expect(await retryA()).toMatchObject({ allSent: true, skipped: false });
    expect(send).toHaveBeenCalledTimes(2);
    const newJob = await reminder(a.token);
    expect(await newJob()).toMatchObject({ allSent: true, skipped: false });
    expect(send).toHaveBeenCalledTimes(3);
    expect(send.mock.calls.map(([request]) => request.token)).toEqual([
      'shared-installation',
      'shared-installation',
      'shared-installation',
    ]);
    expect(
      await db.select().from(pushDeliveries).where(eq(pushDeliveries.deviceId, old.id)),
    ).toEqual(receipts);
  });

  it('does not replay a delivered job after explicit logout and registration on the same phone', async () => {
    const user = await registerUser(app);
    const send = vi.spyOn(harmony, 'sendHarmonyPush').mockResolvedValue({ ok: true });
    const old = await upsertPushDevice(user.id, 'harmony', 'same-phone');
    const attempt = await reminder(user.token);
    expect(await attempt()).toMatchObject({ allSent: true });
    const receipts = await db.select().from(pushDeliveries);
    expect(receipts).toMatchObject([{ deviceId: old.id, status: 'sent' }]);
    await unbind(user.token, old.id);
    expect(await attempt()).toMatchObject({ skipped: true });
    const fresh = await upsertPushDevice(user.id, 'harmony', 'same-phone');
    expect(fresh.id).not.toBe(old.id);
    await unbind(user.token, old.id);
    expect(await attempt()).toMatchObject({ skipped: false, allSent: true });
    expect(send).toHaveBeenCalledTimes(1);
    expect(await db.select().from(pushDeliveries)).toEqual(receipts);
  });

  it('serializes logout with concurrent registrations and isolates providers', async () => {
    const a = await registerUser(app);
    const b = await registerUser(app, 'other');
    const old = await upsertPushDevice(a.id, 'harmony', 'shared');
    const androidDevice = await upsertPushDevice(a.id, 'huawei', 'shared');
    const [first, second] = await Promise.all([
      upsertPushDevice(b.id, 'harmony', 'shared'),
      upsertPushDevice(b.id, 'harmony', 'shared'),
      unregisterPushDevice(a.id, old.id),
    ]);
    expect(first.id).toBe(second.id);
    expect(first.id).not.toBe(old.id);
    await unbind(a.token, old.id);
    const active = await db.select().from(pushDevices).where(eq(pushDevices.token, 'shared'));
    expect(active).toHaveLength(2);
    expect(active).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ id: first.id, userId: b.id, provider: 'harmony' }),
        expect.objectContaining({ id: androidDevice.id, userId: a.id, provider: 'huawei' }),
      ]),
    );
  });

  it('does not send a queued second device after it was unbound during the first send', async () => {
    const user = await registerUser(app);
    const a = await upsertPushDevice(user.id, 'harmony', 'alpha');
    const b = await upsertPushDevice(user.id, 'harmony', 'beta');
    const send = vi.spyOn(harmony, 'sendHarmonyPush').mockImplementation(async ({ token }) => {
      await unbind(user.token, token === 'alpha' ? b.id : a.id);
      return { ok: true };
    });
    const attempt = await reminder(user.token);
    expect(await attempt()).toMatchObject({ allSent: true });
    expect(await attempt()).toMatchObject({ allSent: true });
    expect(send).toHaveBeenCalledTimes(1);
    expect(await db.select().from(pushDeliveries)).toHaveLength(1);
  });

  it('ignores a stale failed receipt if that device logs out during another device’s retry', async () => {
    const user = await registerUser(app);
    const a = await upsertPushDevice(user.id, 'harmony', 'a-phone');
    const b = await upsertPushDevice(user.id, 'harmony', 'b-phone');
    const send = vi.spyOn(harmony, 'sendHarmonyPush').mockResolvedValue({
      ok: false,
      permanent: false,
      invalidToken: false,
      error: 'retry',
    });
    const attempt = await reminder(user.token);
    expect(await attempt()).toMatchObject({ allSent: false, allDone: false, retryable: true });
    send.mockImplementation(async ({ token }) => {
      await unbind(user.token, token === 'a-phone' ? b.id : a.id);
      return { ok: true };
    });
    expect(await attempt()).toMatchObject({ allSent: true, allDone: true, retryable: false });
    expect(send).toHaveBeenCalledTimes(3);
    const receipts = await db.select().from(pushDeliveries);
    expect(receipts.map((r) => r.status).sort()).toEqual(['failed', 'sent']);
  });

  it('does not retry a temporary failure that arrives after a transfer', async () => {
    const a = await registerUser(app);
    const b = await registerUser(app, 'other');
    const original = await upsertPushDevice(a.id, 'harmony', 'transferred-installation');
    const send = vi.spyOn(harmony, 'sendHarmonyPush').mockImplementation(async ({ token }) => {
      await upsertPushDevice(b.id, 'harmony', token);
      return { ok: false, permanent: false, invalidToken: false, error: 'retry ' + token };
    });
    const attempt = await reminder(a.token);
    expect(await attempt()).toMatchObject({ skipped: true, retryable: false, lastError: null });
    expect(await attempt()).toMatchObject({ skipped: true });
    expect(send).toHaveBeenCalledTimes(1);
    const [receipt] = await db.select().from(pushDeliveries);
    expect(receipt).toMatchObject({ deviceId: original.id, status: 'failed', permanent: false });
    expect(receipt?.lastError).not.toContain('transferred-installation');
  });

  it('retires an invalid token without persisting provider echoes or retrying that device', async () => {
    const user = await registerUser(app);
    const device = await upsertPushDevice(user.id, 'harmony', 'expired-installation');
    const send = vi.spyOn(harmony, 'sendHarmonyPush').mockResolvedValue({
      ok: false,
      permanent: true,
      invalidToken: true,
      error: 'Invalid token: expired-installation',
    });
    const attempt = await reminder(user.token);
    const failed = await attempt();
    expect(failed).toMatchObject({ allSent: false, allDone: true, retryable: false });
    expect(failed.lastError).not.toContain('expired-installation');
    const receipts = await db.select().from(pushDeliveries);
    expect(receipts).toMatchObject([{ deviceId: device.id, status: 'failed', permanent: true }]);
    expect(receipts[0]?.lastError).not.toContain('expired-installation');
    await unbind(user.token, device.id);
    expect(await attempt()).toMatchObject({ skipped: true, retryable: false });
    expect(send).toHaveBeenCalledTimes(1);
    expect(await db.select().from(pushDeliveries)).toEqual(receipts);
  });

  it('keeps an in-flight invalid-token reply on the old binding without revoking the new owner', async () => {
    const a = await registerUser(app);
    const b = await registerUser(app, 'other');
    const old = await upsertPushDevice(a.id, 'harmony', 'transferred');
    const send = vi
      .spyOn(harmony, 'sendHarmonyPush')
      .mockImplementationOnce(async () => {
        await upsertPushDevice(b.id, 'harmony', 'transferred');
        return { ok: false, permanent: true, invalidToken: true, error: 'inactive' };
      })
      .mockResolvedValue({ ok: true });
    const pending = await reminder(a.token);
    expect(await pending()).toMatchObject({ allSent: false, allDone: true, retryable: false });
    expect(await pending()).toMatchObject({ skipped: true });
    expect(await db.select().from(pushDeliveries)).toMatchObject([
      { deviceId: old.id, status: 'failed', permanent: true },
    ]);
    const next = await reminder(b.token);
    expect(await next()).toMatchObject({ allSent: true, skipped: false });
    expect(send).toHaveBeenCalledTimes(2);
  });
});

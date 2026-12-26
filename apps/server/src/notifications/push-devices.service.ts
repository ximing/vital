import { createHash, randomUUID } from 'node:crypto';
import { and, eq, inArray, notLike } from 'drizzle-orm';
import type { PushProvider } from '@vital/dto';
import { getDb, type Database } from '../db/index.js';
import { AppError } from '../errors.js';
import {
  pushDeliveries,
  pushDevices,
  type NotificationOutboxRow,
  type PushDeviceRow,
} from '../db/schema.js';
import { harmonyPushConfigured, sendHarmonyPush } from './harmony-push.js';
import { huaweiPushConfigured, pushTargetOf, sendHuaweiPush } from './huawei-push.js';

// A registration can be revoked without deleting its delivery history. The
// reserved marker replaces the actual provider token. Its owner-scoped digest
// lets retries recognize a successful send after the same user registers the
// same device again. The suffix keeps separate registrations unique.
const retiredPrefix = 'vital:unbound:';

function fingerprint(device: PushDeviceRow): string {
  return createHash('sha256')
    .update(device.userId)
    .update('\0')
    .update(device.provider)
    .update('\0')
    .update(device.token)
    .digest('hex');
}

function activeFor(userId: string) {
  return and(eq(pushDevices.userId, userId), notLike(pushDevices.token, retiredPrefix + '%'));
}

function activeBinding(userId: string, id: string) {
  return and(activeFor(userId), eq(pushDevices.id, id));
}

async function retireBinding(tx: Pick<Database, 'update'>, device: PushDeviceRow): Promise<void> {
  await tx
    .update(pushDevices)
    .set({ token: retiredPrefix + fingerprint(device) + ':' + device.id, updatedAt: new Date() })
    .where(activeBinding(device.userId, device.id));
}

export async function unregisterPushDevice(userId: string, id: string): Promise<void> {
  await getDb().transaction(async (tx) => {
    const [device] = await tx
      .select()
      .from(pushDevices)
      .where(activeBinding(userId, id))
      .for('update');
    if (device) await retireBinding(tx, device);
  });
}

export async function upsertPushDevice(
  userId: string,
  provider: PushProvider,
  token: string,
): Promise<{ id: string; provider: PushProvider }> {
  if (token.trim().toLowerCase().startsWith(retiredPrefix)) {
    throw AppError.of(400, 'VALIDATION_ERROR');
  }
  const now = new Date();
  const fresh = { id: randomUUID(), userId, provider, token, createdAt: now, updatedAt: now };
  return getDb().transaction(async (tx) => {
    // The unique provider/token pair serializes overlapping first registrations.
    // A same-owner refresh retains the original UUID and its delivery receipts.
    const [saved] = await tx
      .insert(pushDevices)
      .values(fresh)
      .onConflictDoUpdate({
        target: [pushDevices.provider, pushDevices.token],
        set: { updatedAt: now },
      })
      .returning();
    if (!saved) throw new Error('Failed to register push device');
    if (saved.userId === userId) return { id: saved.id, provider };

    // Keep the original user's receipts on the original binding. A delayed
    // logout after A → B → A cannot revoke the final registration.
    await retireBinding(tx, saved);
    await tx.insert(pushDevices).values(fresh);
    return { id: fresh.id, provider };
  });
}

export type HuaweiDeliverySummary = {
  skipped: boolean;
  allSent: boolean;
  allDone: boolean;
  retryable: boolean;
  lastError: string | null;
};

export async function deliverHuaweiForJob(
  job: NotificationOutboxRow,
  now: Date,
  copy: { title: string; msg: string },
): Promise<HuaweiDeliverySummary> {
  const enabled: PushProvider[] = [];
  if (huaweiPushConfigured()) enabled.push('huawei');
  if (harmonyPushConfigured()) enabled.push('harmony');
  if (enabled.length === 0) {
    return { skipped: true, allSent: true, allDone: true, retryable: false, lastError: null };
  }
  const devices = await getDb()
    .select()
    .from(pushDevices)
    .where(and(activeFor(job.userId), inArray(pushDevices.provider, enabled)));
  if (devices.length === 0) {
    return { skipped: true, allSent: true, allDone: true, retryable: false, lastError: null };
  }

  const priorRows = await getDb()
    .select({ receipt: pushDeliveries, token: pushDevices.token })
    .from(pushDeliveries)
    .innerJoin(pushDevices, eq(pushDevices.id, pushDeliveries.deviceId))
    .where(and(eq(pushDeliveries.outboxId, job.id), eq(pushDevices.userId, job.userId)));
  const prior = new Map(priorRows.map(({ receipt }) => [receipt.deviceId, receipt]));
  const sentBefore = new Set(
    priorRows
      .filter(({ receipt, token }) => receipt.status === 'sent' && token.startsWith(retiredPrefix))
      .map(({ token }) => token.slice(0, token.lastIndexOf(':'))),
  );
  const alreadySent = (device: PushDeviceRow) =>
    sentBefore.size > 0 && sentBefore.has(retiredPrefix + fingerprint(device));
  const target = pushTargetOf(job);
  let delivered = false;
  let permanentError: string | null = null;
  const transientErrors = new Map<string, string>();

  for (const device of devices) {
    const done = prior.get(device.id);
    if (alreadySent(device) || done?.status === 'sent') {
      delivered = true;
      continue;
    }
    // The previous device's provider call could have taken several seconds.
    // Recheck ownership before sending, without holding a DB lock over the network.
    const [active] = await getDb()
      .select({ token: pushDevices.token })
      .from(pushDevices)
      .where(activeBinding(job.userId, device.id));
    if (!active) continue;
    if (done?.permanent) {
      permanentError = '设备推送永久失败';
      continue;
    }
    const send = device.provider === 'harmony' ? sendHarmonyPush : sendHuaweiPush;
    const result = await send({
      token: active.token,
      title: copy.title,
      body: copy.msg,
      target,
    });
    // Provider messages can echo the token. Keep it out of the outbox and
    // historical receipts, including after a registration changes hands.
    const error = result.ok
      ? null
      : result.invalidToken
        ? '设备推送令牌已失效'
        : result.error.replaceAll(active.token, '[设备令牌]').slice(0, 500);
    const permanent = !result.ok && (result.permanent || result.invalidToken);
    const receipt = {
      status: result.ok ? 'sent' : 'failed',
      permanent,
      lastError: error,
      sentAt: result.ok ? now : null,
      updatedAt: now,
    };
    await getDb().transaction(async (tx) => {
      if (!result.ok && result.invalidToken) await retireBinding(tx, device);
      if (done) {
        await tx.update(pushDeliveries).set(receipt).where(eq(pushDeliveries.id, done.id));
      } else {
        await tx.insert(pushDeliveries).values({
          id: randomUUID(),
          outboxId: job.id,
          deviceId: device.id,
          createdAt: now,
          ...receipt,
        });
      }
    });
    if (error === null) delivered = true;
    else if (permanent) permanentError = error;
    else transientErrors.set(device.id, error);
  }

  // A failed attempt may have been followed by logout while we sent to
  // another device. Only live destinations can require another attempt.
  const [pending] = transientErrors.size
    ? await getDb()
        .select({ id: pushDevices.id })
        .from(pushDevices)
        .where(and(activeFor(job.userId), inArray(pushDevices.id, [...transientErrors.keys()])))
        .limit(1)
    : [];
  const retryable = Boolean(pending);
  const allSent = !retryable && permanentError === null;
  return {
    skipped: !delivered && allSent,
    allSent,
    allDone: !retryable,
    retryable,
    lastError: pending ? (transientErrors.get(pending.id) ?? null) : permanentError,
  };
}

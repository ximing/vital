import {
  type CreateNotificationChannelInput,
  type NotificationChannel,
  type NotificationChannelCollection,
  type PatchNotificationChannelInput,
} from '@vital/dto';
import { and, asc, eq } from 'drizzle-orm';
import { getDb } from '../db/index.js';
import { notificationChannels, notificationDeliveries, type NotificationChannelRow } from '../db/schema.js';
import { AppError } from '../errors.js';

function toDto(row: NotificationChannelRow): NotificationChannel {
  return {
    id: row.id,
    type: 'meow',
    enabled: row.enabled,
    config: { nickname: row.config.nickname },
    lastSuccessAt: row.lastSuccessAt?.toISOString() ?? null,
    lastError: row.lastError,
    createdAt: row.createdAt.toISOString(),
    updatedAt: row.updatedAt.toISOString(),
  };
}

async function owned(userId: string, id: string): Promise<NotificationChannelRow> {
  const [row] = await getDb()
    .select()
    .from(notificationChannels)
    .where(eq(notificationChannels.id, id))
    .limit(1);
  if (!row || row.userId !== userId) throw AppError.of(404, 'CHANNEL_NOT_FOUND');
  return row;
}

export async function listChannels(userId: string): Promise<NotificationChannelCollection> {
  const rows = await getDb()
    .select()
    .from(notificationChannels)
    .where(eq(notificationChannels.userId, userId))
    .orderBy(asc(notificationChannels.createdAt));
  return { items: rows.map(toDto) };
}

export function createChannel(
  _userId: string,
  _input: CreateNotificationChannelInput,
): Promise<NotificationChannel> {
  throw AppError.of(400, 'CHANNEL_TYPE_UNSUPPORTED');
}

export async function patchChannel(
  userId: string,
  id: string,
  _input: PatchNotificationChannelInput,
): Promise<NotificationChannel> {
  await owned(userId, id);
  throw AppError.of(400, 'CHANNEL_TYPE_UNSUPPORTED');
}

export async function deleteChannel(userId: string, id: string): Promise<void> {
  const row = await owned(userId, id);
  await getDb().transaction(async (tx) => {
    await tx.delete(notificationDeliveries).where(eq(notificationDeliveries.channelId, row.id));
    await tx
      .delete(notificationChannels)
      .where(and(eq(notificationChannels.id, row.id), eq(notificationChannels.userId, userId)));
  });
}

export async function testChannel(userId: string, id: string): Promise<void> {
  await owned(userId, id);
  throw AppError.of(400, 'CHANNEL_TYPE_UNSUPPORTED');
}

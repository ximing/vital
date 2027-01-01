import { createHash } from 'node:crypto';
import { idempotencyKeySchema } from '@vital/dto';

/**
 * A UUIDv8 based on a scoped client intent. The existing primary key, including
 * for soft-deleted rows, is the uniqueness boundary for simultaneous retries.
 * Legacy clients without a key still receive a random server-generated UUID.
 */
export function operationId(
  userId: string,
  scope: 'task' | `complete:${string}` | `tick:${string}`,
  header: string | string[] | undefined,
): string | undefined {
  if (header === undefined) return undefined;
  const key = idempotencyKeySchema.parse(header);
  const digest = createHash('sha256').update(JSON.stringify([userId, scope, key])).digest();
  digest.writeUInt8((digest.readUInt8(6) & 0x0f) | 0x80, 6);
  digest.writeUInt8((digest.readUInt8(8) & 0x3f) | 0x80, 8);
  const hex = digest.toString('hex', 0, 16);
  return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join('-');
}

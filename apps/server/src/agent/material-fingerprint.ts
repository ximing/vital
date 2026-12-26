import { createHash } from 'node:crypto';
import { and, eq } from 'drizzle-orm';
import type { LlmCapability } from '@vital/dto';
import { getDb } from '../db/index.js';
import { agentMaterialFingerprints } from '../db/schema.js';
import { resolveModelFor } from '../llm/models.js';
import { loadLlmStore } from '../llm/store.js';

export type MaterialKind = 'today.layout' | 'rhythm' | 'outcome.cluster' | 'outcome.headline';

function sortValue(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(sortValue);
  if (typeof value === 'object' && value !== null) {
    const record = value as Record<string, unknown>;
    const sorted: Record<string, unknown> = {};
    for (const key of Object.keys(record).sort()) sorted[key] = sortValue(record[key]);
    return sorted;
  }
  return value;
}

/** Stable hash of the facts a background model call is allowed to see. */
export function materialFingerprint(value: unknown): string {
  return createHash('sha256').update(JSON.stringify(sortValue(value))).digest('hex');
}

export async function modelConfigured(userId: string, capability: LlmCapability): Promise<boolean> {
  return resolveModelFor(await loadLlmStore(userId), capability) !== null;
}

/**
 * Record this input before the model call.
 * Returns false when the same input was already sent, whether that call succeeded or failed.
 */
export async function claimFreshMaterial(
  userId: string,
  kind: MaterialKind,
  fingerprint: string,
  now: Date,
  subject = '',
): Promise<boolean> {
  const db = getDb();
  const [existing] = await db
    .select({ fingerprint: agentMaterialFingerprints.fingerprint })
    .from(agentMaterialFingerprints)
    .where(
      and(
        eq(agentMaterialFingerprints.userId, userId),
        eq(agentMaterialFingerprints.kind, kind),
        eq(agentMaterialFingerprints.subject, subject),
      ),
    )
    .limit(1);
  if (existing?.fingerprint === fingerprint) return false;
  await db
    .insert(agentMaterialFingerprints)
    .values({ userId, kind, subject, fingerprint, updatedAt: now })
    .onConflictDoUpdate({
      target: [
        agentMaterialFingerprints.userId,
        agentMaterialFingerprints.kind,
        agentMaterialFingerprints.subject,
      ],
      set: { fingerprint, updatedAt: now },
    });
  return true;
}

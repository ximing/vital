import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { eq, inArray } from 'drizzle-orm';
import { DateTime } from 'luxon';
import type { AgentMetricsResponse } from '@vital/dto';
import { getDb } from '../../src/db/index.js';
import {
  agentActions,
  agentChatBudgets,
  agentChatConversations,
  agentChatMessages,
  agentChatPreviews,
  agentMaterialFingerprints,
  agentMemory,
  agentUsage,
  continuityContractRevisions,
  continuityContracts,
  continuityDependencies,
  continuityEvidence,
  continuityEvidenceLinks,
  continuityEvents,
  continuityExperiments,
  continuityExposures,
  continuityInterventions,
  continuityMemorySuppressions,
  continuityOpportunities,
  continuityProtectedBlocks,
  continuityUserSettings,
  days,
  energyLogs,
  explorationProposals,
  explorationVerifications,
  explorationWindows,
  inboxExtractJobs,
  inboxIdempotencyResponses,
  inboxItems,
  oidcIdentities,
  todayLayouts,
  userInwitConfig,
  users,
} from '../../src/db/schema.js';
import { agentAdoptionDaily } from '../../src/agent/metrics.service.js';
import { FIXTURE_TZ, FIXTURE_USER_ID, seedFixture } from './fixture.js';

/** Offline, repeatable evaluation of the agent feedback metrics (proposed/adopted/dismissed/undone/adoptionRate/costPerAdopted). */
export const EVAL_WINDOW_DAYS = 30;

const here = dirname(fileURLToPath(import.meta.url));
export const SNAPSHOT_DIR = resolve(here, '__snapshots__');
export const BASELINE_PATH = resolve(SNAPSHOT_DIR, 'baseline.json');
export const LATEST_PATH = resolve(SNAPSHOT_DIR, 'latest.json');

export interface AgentEvalSnapshot {
  version: 1;
  windowDays: number;
  timezone: string;
  summary: {
    proposed: number;
    adopted: number;
    dismissed: number;
    undone: number;
    adoptionRate: number;
  };
  perCapability: AgentMetricsResponse['summary']['perCapability'];
  /** Daily rows keyed by days-ago (0 = today in the fixture timezone) so the snapshot stays valid across days. */
  daily: {
    dayOffset: number;
    proposed: number;
    adopted: number;
    dismissed: number;
    undone: number;
    adoptionRate: number;
  }[];
}

/**
 * Reseed the fixture user (clears their actions/usage/memory) and
 * compute the snapshot. `tamper` flips one accepted feedback to dismissed —
 * the mutation `--check` must always catch.
 */
export async function buildSnapshot(opts: { tamper?: boolean } = {}): Promise<AgentEvalSnapshot> {
  const db = getDb();
  await db.delete(agentChatMessages).where(eq(agentChatMessages.userId, FIXTURE_USER_ID));
  await db.delete(agentChatPreviews).where(eq(agentChatPreviews.userId, FIXTURE_USER_ID));
  await db.delete(agentChatConversations).where(eq(agentChatConversations.userId, FIXTURE_USER_ID));
  await db.delete(agentChatBudgets).where(eq(agentChatBudgets.userId, FIXTURE_USER_ID));
  await db.delete(agentActions).where(eq(agentActions.userId, FIXTURE_USER_ID));
  await db.delete(agentUsage).where(eq(agentUsage.userId, FIXTURE_USER_ID));
  await db.delete(agentMemory).where(eq(agentMemory.userId, FIXTURE_USER_ID));
  const fixtureInbox = await db
    .select({ id: inboxItems.id })
    .from(inboxItems)
    .where(eq(inboxItems.userId, FIXTURE_USER_ID));
  if (fixtureInbox.length > 0) {
    await db
      .delete(inboxIdempotencyResponses)
      .where(
        inArray(
          inboxIdempotencyResponses.inboxItemId,
          fixtureInbox.map((row) => row.id),
        ),
      );
  }
  await db.delete(energyLogs).where(eq(energyLogs.userId, FIXTURE_USER_ID));
  await db.delete(days).where(eq(days.userId, FIXTURE_USER_ID));
  await db.delete(continuityExposures).where(eq(continuityExposures.userId, FIXTURE_USER_ID));
  await db.delete(continuityInterventions).where(eq(continuityInterventions.userId, FIXTURE_USER_ID));
  await db.delete(continuityExperiments).where(eq(continuityExperiments.userId, FIXTURE_USER_ID));
  await db.delete(continuityEvidenceLinks).where(eq(continuityEvidenceLinks.userId, FIXTURE_USER_ID));
  await db.delete(continuityEvidence).where(eq(continuityEvidence.userId, FIXTURE_USER_ID));
  await db.delete(continuityOpportunities).where(eq(continuityOpportunities.userId, FIXTURE_USER_ID));
  await db.delete(continuityEvents).where(eq(continuityEvents.userId, FIXTURE_USER_ID));
  await db
    .delete(continuityMemorySuppressions)
    .where(eq(continuityMemorySuppressions.userId, FIXTURE_USER_ID));
  await db.delete(continuityDependencies).where(eq(continuityDependencies.userId, FIXTURE_USER_ID));
  await db
    .delete(continuityProtectedBlocks)
    .where(eq(continuityProtectedBlocks.userId, FIXTURE_USER_ID));
  await db
    .delete(continuityContractRevisions)
    .where(eq(continuityContractRevisions.userId, FIXTURE_USER_ID));
  await db.delete(continuityContracts).where(eq(continuityContracts.userId, FIXTURE_USER_ID));
  await db.delete(continuityUserSettings).where(eq(continuityUserSettings.userId, FIXTURE_USER_ID));
  await db.delete(explorationVerifications).where(eq(explorationVerifications.userId, FIXTURE_USER_ID));
  await db.delete(explorationProposals).where(eq(explorationProposals.userId, FIXTURE_USER_ID));
  await db.delete(explorationWindows).where(eq(explorationWindows.userId, FIXTURE_USER_ID));
  await db.delete(userInwitConfig).where(eq(userInwitConfig.userId, FIXTURE_USER_ID));
  await db.delete(inboxExtractJobs).where(eq(inboxExtractJobs.userId, FIXTURE_USER_ID));
  await db.delete(todayLayouts).where(eq(todayLayouts.userId, FIXTURE_USER_ID));
  await db.delete(agentMaterialFingerprints).where(eq(agentMaterialFingerprints.userId, FIXTURE_USER_ID));
  await db.delete(oidcIdentities).where(eq(oidcIdentities.userId, FIXTURE_USER_ID));
  await db.delete(users).where(eq(users.id, FIXTURE_USER_ID));
  await seedFixture(db, opts);
  const metrics = await agentAdoptionDaily(FIXTURE_USER_ID, EVAL_WINDOW_DAYS, FIXTURE_TZ);
  return normalize(metrics);
}

function normalize(metrics: AgentMetricsResponse): AgentEvalSnapshot {
  const today = DateTime.now().setZone(FIXTURE_TZ).startOf('day');
  const dayOffset = (date: string): number =>
    Math.round(
      today
        .diff(DateTime.fromISO(date, { zone: FIXTURE_TZ }).startOf('day'), 'days')
        .as('days'),
    );
  return {
    version: 1,
    windowDays: EVAL_WINDOW_DAYS,
    timezone: FIXTURE_TZ,
    summary: {
      proposed: metrics.summary.proposed,
      adopted: metrics.summary.adopted,
      dismissed: metrics.summary.dismissed,
      undone: metrics.summary.undone,
      adoptionRate: metrics.summary.adoptionRate,
    },
    perCapability: metrics.summary.perCapability,
    daily: metrics.daily.map((row) => ({
      dayOffset: dayOffset(row.date),
      proposed: row.proposed,
      adopted: row.adopted,
      dismissed: row.dismissed,
      undone: row.undone,
      adoptionRate: row.adoptionRate,
    })),
  };
}

/** Top-level key differences between two snapshots; empty means identical. */
export function diffSnapshots(baseline: unknown, fresh: unknown): string[] {
  const left = (baseline ?? {}) as Record<string, unknown>;
  const right = (fresh ?? {}) as Record<string, unknown>;
  const diffs: string[] = [];
  for (const key of new Set([...Object.keys(left), ...Object.keys(right)])) {
    const a = JSON.stringify(left[key]);
    const b = JSON.stringify(right[key]);
    if (a !== b) diffs.push(`${key}: baseline ${a ?? 'undefined'} ≠ fresh ${b ?? 'undefined'}`);
  }
  return diffs;
}

import { randomUUID } from 'node:crypto';
import type { ModelUsage } from '@soiljs/models';
import type { PricedModel } from './pricing.js';
export interface UsageResult {
  usage: ModelUsage;
  finishReason: string;
}
import { and, eq } from 'drizzle-orm';
import { getDb } from '../db/index.js';
import { agentJobs, agentUsage } from '../db/schema.js';
import { executionContext, telemetryErrorCode } from '../agent/executions.service.js';
import { logger } from '../utils/logger.js';
import { currentAgentJob, LostAgentJobLeaseError, ownsAgentJob } from '../agent/job-runtime.js';
import { reserveBackgroundModelCall } from '../agent/model-budget.js';
import { modelResponseError } from './model-errors.js';
import { costMicrosFromUsage } from './pricing.js';

/** Shared owner of individual model request accounting, for both completion and Agent streams. */
export async function beginModelCall(input: {
  userId: string;
  capability: string;
  provider: string;
  model: string;
  priced: boolean;
  pricedModel?: PricedModel;
}) {
  const context = executionContext();
  if (!context || context.userId !== input.userId)
    throw new Error('model call requires execution context');
  const id = randomUUID();
  const startedAt = new Date();
  const job = currentAgentJob();
  if (job && job.userId !== input.userId) throw new Error('model job user mismatch');
  await getDb().transaction(async (tx) => {
    if (job) {
      const [owned] = await tx
        .select({ id: agentJobs.id })
        .from(agentJobs)
        .where(ownsAgentJob(job))
        .for('share');
      if (!owned) throw new LostAgentJobLeaseError();
      // Embed and rerank are retrieval. The daily cap stays for layout, cluster, and distill.
      const retrieval = input.capability === 'agent.embed' || input.capability === 'agent.rerank';
      if (
        !retrieval &&
        !('manual' in job.payload && job.payload.manual) &&
        job.jobType !== 'task.draft'
      ) {
        await reserveBackgroundModelCall(tx, input.userId, startedAt);
      }
    }
    await tx.insert(agentUsage).values({
      id,
      userId: input.userId,
      jobId: context.jobId,
      executionId: context.id,
      leaseToken: job?.leaseToken ?? null,
      jobGeneration: job?.claimedGeneration ?? null,
      capability: input.capability.replace(/^(agent|task)\./, ''),
      provider: input.provider,
      model: input.model,
      status: 'running',
      createdAt: startedAt,
    });
  });
  let settled = false;
  return async (message?: UsageResult, error?: unknown): Promise<void> => {
    if (settled) return;
    settled = true;
    const failed =
      error !== undefined ||
      !message ||
      ['error', 'aborted', 'length'].includes(message.finishReason);
    const usage = message?.usage;

    const finishedAt = new Date();
    try {
      await getDb()
        .update(agentUsage)
        .set({
          status: failed ? 'failed' : 'succeeded',
          reason:
            error !== undefined
              ? telemetryErrorCode(error)
              : message?.finishReason === 'aborted'
                ? 'LLM_TIMEOUT'
                : message?.finishReason === 'length'
                  ? 'LLM_OUTPUT_TRUNCATED'
                  : failed
                    ? modelResponseError(message?.finishReason ?? 'error', undefined).code
                    : null,
          promptTokens: usage?.inputTokens ?? null,
          completionTokens: usage?.outputTokens ?? null,
          costMicros:
            usage && input.pricedModel ? costMicrosFromUsage(input.pricedModel, usage) : null,
          finishedAt,
          durationMs: finishedAt.getTime() - startedAt.getTime(),
        })
        .where(
          and(
            eq(agentUsage.id, id),
            eq(agentUsage.userId, input.userId),
            eq(agentUsage.status, 'running'),
          ),
        );
    } catch (finalizeError) {
      logger.error('agent.usage.finalize_failed', finalizeError);
    }
  };
}

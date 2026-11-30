/* eslint-disable @typescript-eslint/no-non-null-assertion -- persisted test rows */
import { and, eq } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { afterAll, beforeAll, beforeEach, expect, it, vi } from 'vitest';
import { enqueueAgentJob, processDueAgentJobs } from '../../src/agent/jobs.js';
import { processTodayLayout } from '../../src/agent/today-layout.js';
import { buildFastify } from '../../src/app.js';
import { getDb } from '../../src/db/index.js';
import { agentExecutions, agentJobs, users } from '../../src/db/schema.js';
import { resetDb } from '../helpers/db.js';
import { registerUser } from '../helpers/session.js';

vi.mock('../../src/agent/today-layout.js', () => ({ processTodayLayout: vi.fn(() => Promise.resolve('done')) }));
let app: FastifyInstance;
beforeAll(async () => { app = await buildFastify(); });
beforeEach(async () => { await resetDb(); vi.clearAllMocks(); });
afterAll(async () => { await app.close(); });

it.each([
  ['Asia/Shanghai', '2026-11-29T16:00:00Z', '2026-11-29T15:59:59Z'],
  ['Asia/Shanghai', '2026-11-30T04:00:00Z', '2026-11-30T03:59:59Z'],
  ['America/New_York', '2026-11-30T05:00:00Z', '2026-11-30T04:59:59Z'],
])('finishes expired layouts before model work at a slot boundary in %s', async (timezone, clock, scheduled) => {
  const user = await registerUser(app);
  await getDb().update(users).set({ timezone }).where(eq(users.id, user.id));
  const id = await enqueueAgentJob(getDb(), {
    userId: user.id, jobType: 'today.layout', payload: { date: '2026110321', trigger: 'schedule' },
    dedupKey: `expiry:${user.id}`, scheduledAt: new Date(scheduled),
  });
  // Reproduce a budget-deferred old job waking at the next slot/day.
  await getDb().update(agentJobs).set({ nextAttemptAt: new Date(clock), lastError: 'DAILY_MODEL_BUDGET' }).where(eq(agentJobs.id, id!));
  await processDueAgentJobs(new Date(clock));
  expect(processTodayLayout).not.toHaveBeenCalled();
  const [job] = await getDb().select().from(agentJobs).where(eq(agentJobs.id, id!));
  expect(job!.status).toBe('done');
  expect(job!.nextAttemptAt).toBeNull();
  const [execution] = await getDb().select().from(agentExecutions).where(and(eq(agentExecutions.jobId, id!), eq(agentExecutions.reason, 'EXPIRED_LAYOUT')));
  expect(execution!.status).toBe('skipped');
});

it('runs a current-slot layout, including a freshly rearmed completion job', async () => {
  const user = await registerUser(app);
  await getDb().update(users).set({ timezone: 'Asia/Shanghai' }).where(eq(users.id, user.id));
  const now = new Date('2026-11-30T04:00:00Z');
  const input = { userId: user.id, jobType: 'today.layout', payload: { date: '2026-11-29', trigger: 'task.complete' as const }, dedupKey: `complete:${user.id}` };
  await enqueueAgentJob(getDb(), { ...input, scheduledAt: new Date('2026-11-29T04:00:00Z') });
  await enqueueAgentJob(getDb(), { ...input, scheduledAt: now });
  await processDueAgentJobs(now);
  expect(processTodayLayout).toHaveBeenCalledOnce();
});

import { modelFailure } from '../helpers/models.js';
/* eslint-disable @typescript-eslint/no-non-null-assertion -- test row assertions */
import { randomUUID } from 'node:crypto';
import {

  modelResult,
  scriptedModel,
  toolCall,
} from '../helpers/models.js';
import { and, eq } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { enqueueAgentJob, enqueueOutcomeRefresh, processDueAgentJobs } from '../../src/agent/jobs.js';
import { buildFastify } from '../../src/app.js';
import { getDb } from '../../src/db/index.js';
import { agentActions, agentJobs, agentMaterialFingerprints, agentMemory, agentUsage, habits, outcomes, tasks } from '../../src/db/schema.js';
import { setModelResolveOverride } from '../../src/llm/models.js';
import { refreshOutcomeRuleFields } from '../../src/outcomes/outcomes.service.js';
import { resetDb } from '../helpers/db.js';
import { injectJson } from '../helpers/http.js';
import { inboxId, registerUser } from '../helpers/session.js';

let app: FastifyInstance;

async function unassignedTasks(token: string): Promise<string[]> {
  const listId = await inboxId(app, token);
  const ids: string[] = [];
  for (let i = 0; i < 4; i++) {
    const res = await injectJson(app, { method: 'POST', url: '/api/v1/tasks', token, payload: { listId, title: `private task ${i}` } });
    expect(res.statusCode).toBe(201);
    ids.push(res.json().id as string);
  }
  return ids;
}

it('cluster ignores foreign IDs and revalidates eligibility changed while the model runs', async () => {
  const alice = await setupFauxUser('alice');
  const bob = await registerUser(app, 'bob');
  const own = await unassignedTasks(alice.token);
  const foreign = await unassignedTasks(bob.token);
  const faux = installFaux();
  faux.setResponses([async (context) => {
    expect(JSON.stringify(context)).not.toContain(foreign[0]);
    await getDb().update(tasks).set({ status: 'done' }).where(eq(tasks.id, own[0]!));
    await getDb().update(tasks).set({ deletedAt: new Date() }).where(eq(tasks.id, own[1]!));
    return modelResult(toolCall('propose_threads', { threads: [
      { name: 'stale proposal', headline: '', taskIds: [own[0]!, own[1]!] },
      { name: 'valid proposal', headline: '', taskIds: [own[2]!, own[3]!, foreign[0]!, foreign[1]!] },
    ] }));
  }]);
  await enqueueAgentJob(getDb(), { userId: alice.id, jobType: 'outcome.cluster', dedupKey: `cluster:${alice.id}`, payload: { date: 'today' }, scheduledAt: new Date() });
  expect(await processDueAgentJobs()).toBe(1);
  const created = await getDb().select().from(outcomes).where(eq(outcomes.userId, alice.id));
  expect(created).toHaveLength(1);
  expect(created[0]?.name).toBe('valid proposal');
  const other = await getDb().select().from(tasks).where(eq(tasks.userId, bob.id));
  expect(other.every(task => task.outcomeId === null)).toBe(true);
  const actions = await getDb().select().from(agentActions).where(eq(agentActions.userId, alice.id));
  expect(actions).toHaveLength(1);
  expect(new Set(actions[0]?.payload['taskIds'] as string[])).toEqual(new Set([own[2], own[3]]));
});

it('cluster does not turn calendar events into threads', async () => {
  const alice = await setupFauxUser('alice');
  const ids = await unassignedTasks(alice.token);
  for (const id of ids) {
    await getDb().update(tasks).set({ calendarKey: `mac:meet:${id}` }).where(eq(tasks.id, id));
  }
  const faux = installFaux();
  faux.setResponses([() => {
    throw new Error('calendar events must not reach the model');
  }]);
  await enqueueAgentJob(getDb(), { userId: alice.id, jobType: 'outcome.cluster', dedupKey: `cluster-cal:${alice.id}`, payload: { date: 'today' }, scheduledAt: new Date() });
  expect(await processDueAgentJobs()).toBe(1);
  const created = await getDb().select().from(outcomes).where(eq(outcomes.userId, alice.id));
  expect(created).toHaveLength(0);
  const rows = await getDb().select().from(tasks).where(eq(tasks.userId, alice.id));
  expect(rows.every((task) => task.outcomeId === null)).toBe(true);
});

it('cluster attaches tasks to an existing thread of the same name', async () => {
  const alice = await setupFauxUser('alice');
  const outcomeId = await createOutcome(alice.token, 'Agent 调研');
  const ids = await unassignedTasks(alice.token);
  const faux = installFaux();
  faux.setResponses([() => modelResult(toolCall('propose_threads', {
    threads: [{ name: 'agent 调研', headline: '继续', taskIds: ids }],
  }))]);
  await enqueueAgentJob(getDb(), { userId: alice.id, jobType: 'outcome.cluster', dedupKey: `cluster-attach:${alice.id}`, payload: { date: 'today' }, scheduledAt: new Date() });
  expect(await processDueAgentJobs()).toBe(1);
  const created = await getDb().select().from(outcomes).where(eq(outcomes.userId, alice.id));
  expect(created).toHaveLength(1);
  expect(created[0]?.id).toBe(outcomeId);
  expect(created[0]?.agentState).toBe('pending');
  const linked = await getDb().select().from(tasks).where(eq(tasks.outcomeId, outcomeId));
  expect(linked).toHaveLength(4);
  const actions = await getDb().select().from(agentActions).where(and(eq(agentActions.userId, alice.id), eq(agentActions.actionType, 'outcome.create')));
  expect(actions).toHaveLength(0);
});

beforeAll(async () => {
  app = await buildFastify();
});

beforeEach(resetDb);

afterEach(() => {
  setModelResolveOverride(null);
});

afterAll(async () => {
  await app.close();
});

/** Route every resolution to a scriptable faux provider (mirror of llm.flow.test.ts). */
function installFaux() {
  const faux = scriptedModel();
  setModelResolveOverride((stored, route, apiKey) => {
    return { bound: faux.bound, model: { id: route.model, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } }, apiKey, route, stored };
  });
  return faux;
}

async function setupFauxUser(name: string): Promise<{ id: string; token: string }> {
  const user = await registerUser(app, name);
  const added = await injectJson(app, {
    method: 'POST',
    url: '/api/v1/llm/providers',
    token: user.token,
    payload: {
      providerId: 'custom',
      label: '测试网关',
      baseUrl: 'http://faux.test/v1',
      apiKey: 'sk-secret',
      models: ['faux-1'],
    },
  });
  expect(added.statusCode).toBe(200);
  const providerId = added.json().providers[0].id as string;
  const routed = await injectJson(app, {
    method: 'PUT',
    url: '/api/v1/llm/routing',
    token: user.token,
    payload: { routing: { default: { providerId, model: 'faux-1' } } },
  });
  expect(routed.statusCode).toBe(200);
  return user;
}

async function createOutcome(token: string, name = '上线 Q3'): Promise<string> {
  const res = await injectJson(app, {
    method: 'POST',
    url: '/api/v1/outcomes',
    token,
    payload: { name },
  });
  expect(res.statusCode).toBe(200);
  return res.json().id as string;
}

async function createTask(token: string, outcomeId: string, title: string): Promise<string> {
  const inbox = await inboxId(app, token);
  const res = await injectJson(app, {
    method: 'POST',
    url: '/api/v1/tasks',
    token,
    payload: { title, listId: inbox, outcomeId },
  });
  expect(res.statusCode).toBe(201);
  return res.json().id as string;
}

async function outcomeRow(outcomeId: string) {
  const [row] = await getDb().select().from(outcomes).where(eq(outcomes.id, outcomeId));
  return row!;
}

describe('agent harness: outcome.refresh', () => {
  it('materializes headline/suggestion, writes the action ledger and usage, one round (critic off)', async () => {
    const alice = await setupFauxUser('alice');
    const faux = installFaux();
    faux.setResponses([
      modelResult(
        toolCall('submit_headline', { headline: '在推进 Q3 上线', suggestion: '先完成设计稿' }),
      ),
    ]);
    const outcomeId = await createOutcome(alice.token);
    await createTask(alice.token, outcomeId, '写设计稿');

    await enqueueOutcomeRefresh(getDb(), alice.id, outcomeId, new Date(), { delayMs: 0 });
    const n = await processDueAgentJobs(new Date());
    expect(n).toBe(1);
    // Critic is disabled by default → exactly one LLM round.
    expect(faux.state.callCount).toBe(1);

    const outcome = await outcomeRow(outcomeId);
    expect(outcome.agentHeadline).toBe('在推进 Q3 上线');
    expect(outcome.agentSuggestion).toBe('先完成设计稿');
    expect(outcome.agentState).toBe('idle');
    expect(outcome.agentUpdatedAt).not.toBeNull();

    const actions = await getDb()
      .select()
      .from(agentActions)
      .where(and(eq(agentActions.userId, alice.id), eq(agentActions.targetId, outcomeId)));
    expect(actions).toHaveLength(2);
    expect(actions.map((a) => a.actionType).sort()).toEqual([
      'outcome.headline',
      'outcome.suggestion',
    ]);
    expect(actions.every((a) => a.feedback === 'pending' && a.jobId !== null)).toBe(true);

    const usage = await getDb().select().from(agentUsage).where(eq(agentUsage.userId, alice.id));
    expect(usage).toHaveLength(1);
    expect(usage[0]!.capability).toBe('headline');
    expect(usage[0]!.model).toBe('faux-1');
    expect(usage[0]!.promptTokens).toBeGreaterThan(0);

    const jobRows = await getDb().select().from(agentJobs).where(eq(agentJobs.userId, alice.id));
    const refreshJob = jobRows.find((j) => j.jobType === 'outcome.refresh')!;
    expect(refreshJob.status).toBe('done');
    expect(refreshJob.lastError).toBeNull();
  });

  it('headline attaches unlinked habits that belong to the thread', async () => {
    const alice = await setupFauxUser('alice');
    const outcomeId = await createOutcome(alice.token, '身体健康');
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/habits',
      token: alice.token,
      payload: { name: '锻炼', kind: 'daily' },
    });
    expect(created.statusCode).toBe(200);
    const habitId = created.json().id as string;

    const faux = installFaux();
    faux.setResponses([
      (context) => {
        expect(JSON.stringify(context)).toContain(habitId);
        expect(JSON.stringify(context)).toContain('锻炼');
        return modelResult(
          toolCall('submit_headline', {
            headline: '近 7 天锻炼有进展',
            suggestion: '今天继续锻炼',
            attachHabitIds: [habitId],
          }),
        );
      },
    ]);

    await enqueueOutcomeRefresh(getDb(), alice.id, outcomeId, new Date(), { delayMs: 0 });
    expect(await processDueAgentJobs(new Date())).toBe(1);

    const [habit] = await getDb().select().from(habits).where(eq(habits.id, habitId));
    expect(habit?.outcomeId).toBe(outcomeId);
    const outcome = await outcomeRow(outcomeId);
    expect(outcome.agentHeadline).toBe('近 7 天锻炼有进展');
    const attached = await getDb()
      .select()
      .from(agentActions)
      .where(and(eq(agentActions.userId, alice.id), eq(agentActions.actionType, 'habit.adjust')));
    expect(attached).toHaveLength(1);
    expect(attached[0]!.targetId).toBe(habitId);
  });

  it('without LLM credentials the job is skipped and rule-layer content is preserved', async () => {
    const alice = await registerUser(app);
    const outcomeId = await createOutcome(alice.token);
    await createTask(alice.token, outcomeId, '写设计稿');
    await refreshOutcomeRuleFields(alice.id, outcomeId);
    const before = await outcomeRow(outcomeId);
    expect(before.ruleNextStep).toBe('写设计稿');

    await enqueueOutcomeRefresh(getDb(), alice.id, outcomeId, new Date(), { delayMs: 0 });
    await processDueAgentJobs(new Date());

    const after = await outcomeRow(outcomeId);
    expect(after.agentHeadline).toBeNull();
    expect(after.agentState).toBe('idle');
    expect(after.ruleNextStep).toBe('写设计稿');

    const jobRows = await getDb().select().from(agentJobs).where(eq(agentJobs.userId, alice.id));
    const refreshJob = jobRows.find((j) => j.jobType === 'outcome.refresh')!;
    expect(refreshJob.status).toBe('done');
    expect(refreshJob.lastError).toBe('skipped:no-llm');
  });

  it('a provider error backs the job off; the retry materializes', async () => {
    const alice = await setupFauxUser('alice');
    const faux = installFaux();
    faux.setResponses([
      modelFailure('error', 'provider 5xx'),
    ]);
    const outcomeId = await createOutcome(alice.token);
    await createTask(alice.token, outcomeId, '写设计稿');

    await enqueueOutcomeRefresh(getDb(), alice.id, outcomeId, new Date(), { delayMs: 0 });
    const t0 = new Date();
    await processDueAgentJobs(t0);

    let jobRows = await getDb().select().from(agentJobs).where(eq(agentJobs.userId, alice.id));
    let refreshJob = jobRows.find((j) => j.jobType === 'outcome.refresh')!;
    expect(refreshJob.status).toBe('pending');
    expect(refreshJob.attemptCount).toBe(1);
    expect(refreshJob.lastError).toBe('LLM_UNAVAILABLE');
    const receipts = () => getDb().select().from(agentMaterialFingerprints).where(and(
      eq(agentMaterialFingerprints.userId, alice.id),
      eq(agentMaterialFingerprints.kind, 'outcome.headline'),
      eq(agentMaterialFingerprints.subject, outcomeId),
    ));
    expect(await receipts()).toHaveLength(0);
    expect(refreshJob.nextAttemptAt!.getTime()).toBeGreaterThanOrEqual(t0.getTime() + 30_000);
    expect(refreshJob.nextAttemptAt!.getTime()).toBeLessThan(t0.getTime() + 40_000);

    faux.setResponses([
      modelResult(
        toolCall('submit_headline', { headline: '恢复了', suggestion: '' }),
      ),
    ]);
    await processDueAgentJobs(new Date(refreshJob.nextAttemptAt!.getTime() + 1_000));

    jobRows = await getDb().select().from(agentJobs).where(eq(agentJobs.userId, alice.id));
    refreshJob = jobRows.find((j) => j.jobType === 'outcome.refresh')!;
    expect(refreshJob.status).toBe('done');
    const outcome = await outcomeRow(outcomeId);
    expect(outcome.agentHeadline).toBe('恢复了');
    expect(await receipts()).toHaveLength(1);
    expect(outcome.agentSuggestion).toBeNull();
  });

  it('POST /outcomes/:id/refresh returns 202 and marks the thread pending', async () => {
    const alice = await registerUser(app);
    const outcomeId = await createOutcome(alice.token);
    const res = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/outcomes/${outcomeId}/refresh`,
      token: alice.token,
    });
    expect(res.statusCode).toBe(202);
    const outcome = await outcomeRow(outcomeId);
    expect(outcome.agentState).toBe('pending');
    const jobRows = await getDb().select().from(agentJobs).where(eq(agentJobs.userId, alice.id));
    expect(jobRows.some((j) => j.jobType === 'outcome.refresh')).toBe(true);

    const other = await registerUser(app, 'bob');
    const forbidden = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/outcomes/${outcomeId}/refresh`,
      token: other.token,
    });
    expect(forbidden.statusCode).toBe(404);
  });

  it('feedback edited applies the edited headline in the same transaction; second feedback 409', async () => {
    const alice = await setupFauxUser('alice');
    const faux = installFaux();
    faux.setResponses([
      modelResult(
        toolCall('submit_headline', { headline: '原始状态', suggestion: '建议' }),
      ),
    ]);
    const outcomeId = await createOutcome(alice.token);
    await createTask(alice.token, outcomeId, '写设计稿');
    await enqueueOutcomeRefresh(getDb(), alice.id, outcomeId, new Date(), { delayMs: 0 });
    await processDueAgentJobs(new Date());

    const [headlineAction] = await getDb()
      .select()
      .from(agentActions)
      .where(and(eq(agentActions.userId, alice.id), eq(agentActions.actionType, 'outcome.headline')));
    const edited = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/agent/actions/${headlineAction!.id}/feedback`,
      token: alice.token,
      payload: { feedback: 'edited', editedPayload: { headline: '用户改后的状态' } },
    });
    expect(edited.statusCode).toBe(200);
    expect(edited.json().feedback).toBe('edited');
    expect((await outcomeRow(outcomeId)).agentHeadline).toBe('用户改后的状态');

    const again = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/agent/actions/${headlineAction!.id}/feedback`,
      token: alice.token,
      payload: { feedback: 'accepted' },
    });
    expect(again.statusCode).toBe(409);
  });

  it('injects distilled memory into the prompt as labelled data', async () => {
    const alice = await setupFauxUser('alice');
    const faux = installFaux();
    await getDb().insert(agentMemory).values({
      id: randomUUID(),
      userId: alice.id,
      kind: 'preference',
      content: '用户偏好：headline 不要出现「冲刺」',
    });

    let seenContext: { messages: readonly { role: string; content: unknown }[] } | null = null;
    faux.setResponses([
      (context) => {
        seenContext = context;
        return modelResult(
          toolCall('submit_headline', { headline: '稳步推进', suggestion: '' }),
        );
      },
    ]);
    const outcomeId = await createOutcome(alice.token);
    await createTask(alice.token, outcomeId, '写设计稿');
    await enqueueOutcomeRefresh(getDb(), alice.id, outcomeId, new Date(), { delayMs: 0 });
    await processDueAgentJobs(new Date());

    expect(seenContext).not.toBeNull();
    const ctx = seenContext!;
    const messageText = (role: string) =>
      ctx.messages
        .filter((message) => message.role === role)
        .map((message) =>
          typeof message.content === 'string' ? message.content : JSON.stringify(message.content),
        )
        .join('\n');
    const userText = messageText('user');
    expect(messageText('system')).toContain('<data>');
    expect(userText).toContain('从用户纠偏中学到的偏好');
    expect(userText).toContain('用户偏好：headline 不要出现「冲刺」');
  });
});

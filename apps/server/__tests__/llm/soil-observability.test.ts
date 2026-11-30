import { gunzipSync } from 'node:zlib';
import { randomUUID } from 'node:crypto';
import { afterEach, expect, it, vi } from 'vitest';
import type { ToolDefinition } from '@soiljs/agent';
import type { BoundModel } from '@soiljs/models';
import type { User } from '../../src/db/schema.js';
import { AppError } from '../../src/errors.js';
import { modelResult, modelUsage, scriptedModel, toolCall } from '../helpers/models.js';

const mocks = vi.hoisted(() => ({
  store: vi.fn(),
  begin: vi.fn(() => Promise.resolve(() => Promise.resolve())),
}));
vi.mock('../../src/llm/telemetry.js', () => ({
  beginModelCall: () => mocks.begin(),
}));
vi.mock('../../src/llm/store.js', () => ({ loadLlmStore: mocks.store }));
vi.mock('../../src/agent/executions.service.js', () => ({
  executionContext: () => ({}),
  withExecution: (_input: unknown, fn: () => unknown) => fn(),
  skipExecution: () => {},
}));
afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  vi.resetModules();
  mocks.begin.mockReset();
  mocks.begin.mockImplementation(() => Promise.resolve(() => Promise.resolve()));
  mocks.store.mockReset();
});

const CANARY = 'vital-canary-decrypted-private-key-9a7b3';
interface IngestSpan {
  spanId?: string;
  parentSpanId?: string | null;
  name?: string;
  kind?: string;
  status?: string;
  attributes?: Record<string, unknown>;
  outputRef?: { body?: { error?: Record<string, unknown>; output?: unknown } } | null;
}
interface IngestItem {
  updateId: string;
  revision: number;
  trace?: {
    name?: string;
    executionStatus?: string;
    tags?: string[];
    hostSessionId?: string;
    hostRunId?: string;
    inputRef?: { body?: unknown } | null;
    outputRef?: { body?: { error?: Record<string, unknown>; output?: unknown } } | null;
  };
  spans?: IngestSpan[];
}
function installTraceCapture() {
  const batches: { items: IngestItem[] }[] = [];
  const bytes: string[] = [];
  vi.stubEnv('AF_CLOUD_ENABLED', 'true');
  vi.stubEnv('AF_CLOUD_INGEST_TOKEN', 'soil_ing_test');
  vi.stubEnv('AF_CLOUD_ENDPOINT', 'https://af.aimo.plus');
  vi.stubEnv('AF_CLOUD_RUNTIME_TOKEN', '');
  vi.stubGlobal(
    'fetch',
    vi.fn<typeof fetch>(async (_url, init) => {
      const buffer = Buffer.from(await new Response(init?.body).arrayBuffer());
      const body =
        new Headers(init?.headers).get('content-encoding') === 'gzip'
          ? gunzipSync(buffer).toString()
          : buffer.toString();
      bytes.push(body);
      const parsed = JSON.parse(body) as { items?: IngestItem[] };
      const items = parsed.items ?? [];
      if (items.length) batches.push({ items });
      return Response.json({
        items: items.map((item, index) => ({
          index,
          updateId: item.updateId,
          revision: item.revision,
          status: 'accepted',
          id: randomUUID(),
          duplicate: false,
        })),
      });
    }),
  );
  return {
    batches,
    bytes,
    items: () => batches.flatMap((batch) => batch.items),
  };
}
function traceError(item: IngestItem | undefined): Record<string, unknown> | undefined {
  return item?.trace?.outputRef?.body?.error;
}
function spanError(span: IngestSpan | undefined): Record<string, unknown> | undefined {
  return span?.outputRef?.body?.error;
}

it('delivers both channels, scrubs canary credentials, rejects remote commands and keeps a stable runtime id', async () => {
  const bytes: string[] = [];
  const hellos: { runtimeId?: string; instanceId?: string; runtimeName?: string }[] = [];
  const pulls: { runtimeId?: string; instanceId?: string }[] = [];
  const ingests: { runtimeId?: string; instanceId?: string }[] = [];
  const batches: {
    items: { updateId: string; revision: number; spans?: unknown[]; trace?: { tags?: string[] } }[];
  }[] = [];
  class Socket {
    readyState = 0;
    bufferedAmount = 0;
    listeners = new Map<string, ((event: { data?: string }) => void)[]>();
    constructor() {
      queueMicrotask(() => {
        this.readyState = 1;
        this.emit('open', {});
      });
    }
    addEventListener(type: string, listener: (event: { data?: string }) => void) {
      this.listeners.set(type, [...(this.listeners.get(type) ?? []), listener]);
    }
    emit(type: string, event: { data?: string }) {
      for (const listener of this.listeners.get(type) ?? []) listener(event);
    }
    send(data: string) {
      bytes.push(data);
      const frame = JSON.parse(data) as {
        type: string;
        runtimeId?: string;
        instanceId?: string;
        runtimeName?: string;
      };
      if (frame.type === 'runtime.hello') {
        hellos.push(frame);
        queueMicrotask(() => {
          this.emit('message', {
            data: JSON.stringify({ type: 'runtime.hello_ack', protocolVersion: '1' }),
          });
        });
      }
      if (frame.type === 'commands.pull_pending') pulls.push(frame);
    }
    close() {
      this.readyState = 3;
      this.emit('close', {});
    }
  }
  vi.stubGlobal('WebSocket', Socket);
  vi.stubGlobal(
    'fetch',
    vi.fn<typeof fetch>(async (url, init) => {
      expect(typeof url === 'string' ? url : url instanceof URL ? url.href : url.url).toContain(
        'af.aimo.plus',
      );
      const buffer = Buffer.from(await new Response(init?.body).arrayBuffer());
      const body =
        new Headers(init?.headers).get('content-encoding') === 'gzip'
          ? gunzipSync(buffer).toString()
          : buffer.toString();
      bytes.push(body);
      const parsed = JSON.parse(body);
      const href = typeof url === 'string' ? url : url instanceof URL ? url.href : url.url;
      if (href.includes('/v1/ingest/events')) ingests.push(parsed);
      if (href.includes('/api/ingest/traces')) {
        batches.push(parsed);
        return Response.json({
          items: parsed.items.map(
            (item: { updateId: string; revision: number }, index: number) => ({
              index,
              updateId: item.updateId,
              revision: item.revision,
              status: 'accepted',
              id: randomUUID(),
              duplicate: false,
            }),
          ),
        });
      }
      return Response.json({ ackedUpToSeq: parsed.toSeq });
    }),
  );
  vi.stubEnv('AF_CLOUD_ENABLED', 'true');
  vi.stubEnv('AF_CLOUD_RUNTIME_TOKEN', 'runtime-test');
  vi.stubEnv('AF_CLOUD_INGEST_TOKEN', 'soil_ing_test');
  vi.stubEnv('AF_CLOUD_ENDPOINT', 'https://af.aimo.plus');
  const { initializeRuntime, closeRuntime } = await import('../../src/agent/runtime-host.js');
  const { initializeObservability, pseudonym } = await import('../../src/llm/observability.js');
  const { completeText, setModelResolveOverride } = await import('../../src/llm/models.js');
  const { encryptSecret } = await import('../../src/llm/crypto.js');
  const { runProposalPass } = await import('../../src/agent/harness.js');
  const { submitHeadlineTool } = await import('../../src/agent/tools.js');
  const canary = 'vital-canary-decrypted-private-key-9a7b3';
  const provider = {
    id: 'saved',
    providerId: 'custom',
    label: 'test',
    apiKeyEnc: encryptSecret(canary),
    models: ['faux-1'],
  };
  mocks.store.mockResolvedValue({
    providers: [provider],
    routing: { default: { providerId: provider.id, model: 'faux-1' } },
  });
  const offline = scriptedModel();
  offline.setResponses([
    modelResult(`answer ${canary}`),
    modelResult(toolCall('submit_headline', { headline: `headline ${canary}`, suggestion: '' })),
  ]);
  setModelResolveOverride((stored, route, apiKey) => ({
    stored,
    route,
    apiKey,
    bound: offline.bound,
    model: { id: route.model, cost: { input: 1, output: 1, cacheRead: 1, cacheWrite: 1 } },
  }));
  const runtime = await initializeRuntime('vital-api');
  const cloud = initializeObservability('vital-api');
  const identityDeadline = Date.now() + 1000;
  while ((!cloud?.runtimeId || !cloud.instanceId) && Date.now() < identityDeadline) {
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  const firstId = cloud?.runtimeId;
  const firstInstanceId = cloud?.instanceId;
  const user = { id: 'raw-private-user-id', timezone: 'UTC', displayName: 'ximing' } as User;
  try {
    await completeText(user, 'agent.headline', {
      messages: [{ role: 'user', content: `prompt ${canary}` }],
    });
    await runProposalPass({
      user,
      capability: 'agent.headline',
      systemPrompt: `system ${canary}`,
      userPrompt: 'test',
      makeTool: submitHeadlineTool,
    });
    expect(pseudonym(user.id)).toBe(pseudonym(user.id));
    expect(pseudonym(user.id)).not.toContain(user.id);
    // The host authorizer also refuses a direct cloud-console command.
    const session = await runtime.openSession({
      id: 'auth-check',
      version: '1',
      model: offline.bound,
    });
    offline.setResponses([modelResult('done')]);
    const turn = await session.send('test');
    await turn.wait();
    await expect(
      runtime.commands.cancel({
        turnId: turn.id,
        actor: { id: 'remote', source: 'cloud_console' },
      }),
    ).rejects.toMatchObject({ name: 'CommandRejectedError' });
  } finally {
    await closeRuntime();
    setModelResolveOverride(null);
  }
  expect(batches.length).toBeGreaterThan(0);
  for (const item of batches.flatMap((batch) => batch.items)) {
    expect(item.trace?.tags).toEqual(expect.arrayContaining(['vital', 'ximing']));
  }
  const generations = batches
    .flatMap((batch) => batch.items.flatMap((item) => item.spans ?? []))
    .filter(
      (span) => !!span && typeof span === 'object' && 'kind' in span && span.kind === 'generation',
    );
  expect(generations).toHaveLength(2);
  const outbound = bytes.join('\n');
  expect(outbound).toContain('runtime.hello');
  expect(outbound).toContain('generation');
  expect(outbound).toContain('businessData');
  expect(outbound).not.toContain(canary);
  expect(outbound).not.toContain(user.id);
  expect(outbound).toContain('allowRemoteCancel');
  for (const flag of [
    'allowRemoteApproval',
    'allowRemoteCancel',
    'allowRemoteSteer',
    'allowRemoteResume',
  ]) {
    expect(outbound).toContain(`"${flag}":false`);
  }
  expect(firstId).toBe('vital-api');
  expect(firstInstanceId).toEqual(expect.stringMatching(/.+/));
  const apiHellos = hellos.filter((frame) => frame.runtimeId === 'vital-api');
  expect(apiHellos.length).toBeGreaterThan(0);
  expect(apiHellos[0]).toMatchObject({
    runtimeId: 'vital-api',
    instanceId: firstInstanceId,
    runtimeName: 'vital-api',
  });
  const apiPulls = pulls.filter((frame) => frame.instanceId === firstInstanceId);
  expect(apiPulls.length).toBeGreaterThan(0);
  for (const frame of apiPulls) expect(frame.runtimeId).toBe('vital-api');
  const apiIngests = ingests.filter((body) => body.runtimeId === 'vital-api');
  expect(apiIngests.length).toBeGreaterThan(0);
  for (const body of apiIngests) expect(body.instanceId).toBe(firstInstanceId);

  // A new ephemeral open keeps the stable runtimeId and mints another instanceId.
  const { cloudConnector } = await import('@soiljs/cloud');
  const { openRuntime, memoryStorage } = await import('@soiljs/agent');
  const hosts: Awaited<ReturnType<typeof openRuntime>>[] = [];
  async function opened(runtimeId: string) {
    const connector = cloudConnector({
      endpoint: 'https://af.aimo.plus',
      token: 'runtime-test',
      runtimeName: runtimeId,
      runtimeId,
      ephemeral: true,
    });
    const host = await openRuntime({ storage: memoryStorage(), cloud: connector });
    hosts.push(host);
    const deadline = Date.now() + 1500;
    while (
      (!connector.runtimeId ||
        !connector.instanceId ||
        !hellos.some((frame) => frame.instanceId === connector.instanceId) ||
        !pulls.some((frame) => frame.instanceId === connector.instanceId)) &&
      Date.now() < deadline
    ) {
      await new Promise((resolve) => setTimeout(resolve, 20));
    }
    return connector;
  }
  try {
    const again = await opened('vital-api');
    expect(again.runtimeId).toBe('vital-api');
    expect(again.instanceId).toEqual(expect.stringMatching(/.+/));
    expect(again.instanceId).not.toBe(firstInstanceId);
    expect(hellos).toContainEqual(
      expect.objectContaining({
        runtimeId: 'vital-api',
        instanceId: again.instanceId,
        runtimeName: 'vital-api',
      }),
    );
    expect(pulls).toContainEqual(
      expect.objectContaining({ runtimeId: 'vital-api', instanceId: again.instanceId }),
    );

    const worker = await opened('vital-worker');
    const workerAgain = await opened('vital-worker');
    expect(worker.runtimeId).toBe('vital-worker');
    expect(workerAgain.runtimeId).toBe('vital-worker');
    expect(worker.instanceId).toEqual(expect.stringMatching(/.+/));
    expect(workerAgain.instanceId).toEqual(expect.stringMatching(/.+/));
    expect(worker.instanceId).not.toBe(workerAgain.instanceId);
    expect(worker.instanceId).not.toBe(again.instanceId);
    expect(worker.runtimeId).not.toBe(again.runtimeId);
    for (const instanceId of [worker.instanceId, workerAgain.instanceId]) {
      expect(hellos).toContainEqual(
        expect.objectContaining({
          runtimeId: 'vital-worker',
          instanceId,
          runtimeName: 'vital-worker',
        }),
      );
      expect(pulls).toContainEqual(
        expect.objectContaining({ runtimeId: 'vital-worker', instanceId }),
      );
    }
  } finally {
    await Promise.all(hosts.map((host) => host.close()));
  }
});

it('an unreachable trace endpoint cannot block a Vital completion or bounded shutdown', async () => {
  vi.stubEnv('AF_CLOUD_ENABLED', 'true');
  vi.stubEnv('AF_CLOUD_INGEST_TOKEN', 'soil_ing_offline');
  vi.stubEnv('AF_CLOUD_RUNTIME_TOKEN', '');
  vi.stubGlobal(
    'fetch',
    vi.fn<typeof fetch>(() => new Promise(() => {})),
  );
  const { initializeObservability, flushObservability } =
    await import('../../src/llm/observability.js');
  const { completeText, setModelResolveOverride } = await import('../../src/llm/models.js');
  const { encryptSecret } = await import('../../src/llm/crypto.js');
  const provider = {
    id: 'offline',
    providerId: 'custom',
    label: 'offline',
    apiKeyEnc: encryptSecret('offline-key'),
    models: ['faux-1'],
  };
  mocks.store.mockResolvedValue({
    providers: [provider],
    routing: { default: { providerId: provider.id, model: 'faux-1' } },
  });
  const model = scriptedModel();
  model.setResponses([modelResult('available despite offline telemetry')]);
  setModelResolveOverride((stored, route, apiKey) => ({
    stored,
    route,
    apiKey,
    bound: model.bound,
    model: { id: route.model, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } },
  }));
  initializeObservability('vital-worker');
  const start = Date.now();
  const result = await completeText({ id: 'user', timezone: 'UTC' } as User, 'agent.headline', {
    messages: [{ role: 'user', content: 'test' }],
  });
  expect(result?.text).toBe('available despite offline telemetry');
  expect(Date.now() - start).toBeLessThan(100);
  await flushObservability();
  setModelResolveOverride(null);
  expect(Date.now() - start).toBeLessThan(4000);
}, 5000);

async function routedModel(canary = CANARY) {
  const { encryptSecret } = await import('../../src/llm/crypto.js');
  const { setModelResolveOverride } = await import('../../src/llm/models.js');
  const provider = {
    id: 'saved',
    providerId: 'custom',
    label: 'test',
    apiKeyEnc: encryptSecret(canary),
    models: ['faux-1'],
  };
  mocks.store.mockResolvedValue({
    providers: [provider],
    routing: { default: { providerId: provider.id, model: 'faux-1' } },
  });
  const model = scriptedModel();
  setModelResolveOverride((stored, route, apiKey) => ({
    stored,
    route,
    apiKey,
    bound: model.bound,
    model: { id: route.model, cost: { input: 1, output: 1, cacheRead: 1, cacheWrite: 1 } },
  }));
  return model;
}

it.each([
  ['deepseek/responses', 'custom', 'deepseek/responses'],
  ['unknown/protocol', 'zhipu', 'provider:vital:zhipu'],
  ['unknown/protocol', 'custom', 'provider:vital:custom'],
])('projects %s with the app provider %s', async (protocolId, providerId, channelId) => {
  const { ModelTrace } = await import('../../src/llm/observability.js');
  const { trackedModel } = await import('../../src/llm/model-transport.js');
  const trace = new ModelTrace('test', 'user', [], true);
  const add = vi.spyOn(trace, 'add');
  const model = scriptedModel('model-name-is-not-a-channel');
  const result = modelResult('answer', {
    usage: modelUsage({
      inputTokens: null,
      outputTokens: 4,
      cacheReadTokens: null,
      cacheWriteTokens: null,
      completeness: 'partial',
    }),
  });
  model.setResponses([result]);
  const onResult = vi.fn();
  await trackedModel({
    userId: 'user', capability: 'test', timezone: 'UTC', trace, onResult,
    resolved: {
      apiKey: '', bound: { ...model.bound, protocolId: protocolId as BoundModel['protocolId'] },
      route: { providerId: 'saved', model: model.bound.model, parameters: { temperature: 0.5 } },
      stored: { id: 'saved', providerId, label: 'test', apiKeyEnc: '', models: [model.bound.model] },
      model: { id: model.bound.model, cost: { input: 1, output: 1, cacheRead: 1, cacheWrite: 1 } },
    },
  }).generate({ messages: [{ role: 'user', content: 'prompt' }] });
  const span = add.mock.calls[0]?.[0];
  const usage = { ...result.usage, source: 'provider' };
  expect(span).toMatchObject({
    kind: 'generation', status: 'completed',
    attributes: {
      projectionContractVersion: 2, channelId, providerId,
      modelId: model.bound.model, callId: span?.spanId,
      usage, physicalAttempts: [{ physicalAttemptIndex: 1, usage }],
      nativeParameters: { temperature: 0.5 },
      inputMessages: [{ role: 'user', content: 'prompt' }],
      outputMessage: { role: 'assistant', content: 'answer' },
    },
  });
  expect(onResult).toHaveBeenCalledOnce();
});

it.each([false, true])('preserves observed stream usage after a later failure: %s', async (completed) => {
  const { ModelTrace } = await import('../../src/llm/observability.js');
  const { trackedModel } = await import('../../src/llm/model-transport.js');
  const trace = new ModelTrace('test', 'user', [], true);
  const add = vi.spyOn(trace, 'add');
  const model = scriptedModel();
  const response = modelResult('answer');
  const bound = trackedModel({
    userId: 'user', capability: 'test', timezone: 'UTC', trace,
    resolved: {
      apiKey: '',
      bound: {
        ...model.bound,
        async *stream() {
          if (completed) yield { type: 'response.completed' as const, response: await Promise.resolve(response) };
          throw new DOMException('cancelled', 'AbortError');
        },
      },
      route: { providerId: 'saved', model: 'faux-1' },
      stored: { id: 'saved', providerId: 'custom', label: 'test', apiKeyEnc: '', models: ['faux-1'] },
      model: { id: 'faux-1', cost: { input: 1, output: 1, cacheRead: 1, cacheWrite: 1 } },
    },
  }, false);
  await expect((async () => {
    const events = [];
    for await (const event of bound.stream({ messages: [] })) events.push(event);
    return events;
  })()).rejects.toThrow();
  const attributes = add.mock.calls[0]?.[0].attributes;
  expect(attributes).toMatchObject({ requestStage: 'dispatched', deliveryState: 'may-have-been-sent' });
  if (completed) {
    const usage = { ...response.usage, totalTokens: 15, source: 'provider' };
    expect(attributes).toMatchObject({ usage, physicalAttempts: [{ physicalAttemptIndex: 1, usage }] });
  } else {
    expect(attributes).not.toHaveProperty('usage');
    expect(attributes).toHaveProperty('physicalAttempts', [{ physicalAttemptIndex: 1 }]);
  }
});

it('reports budget exhaustion for a standalone completion without calling the provider', async () => {
  const captured = installTraceCapture();
  const nextAttemptAt = new Date('2030-01-02T00:00:00.000Z');
  const { DeferredAgentJobError } = await import('../../src/agent/job-runtime.js');
  mocks.begin.mockRejectedValue(new DeferredAgentJobError('DAILY_MODEL_BUDGET', nextAttemptAt));
  const { initializeObservability, flushObservability } = await import('../../src/llm/observability.js');
  const { completeText, setModelResolveOverride } = await import('../../src/llm/models.js');
  const model = await routedModel();
  initializeObservability('vital-api');
  const user = { id: 'raw-private-user-id', timezone: 'UTC' } as User;
  try {
    await expect(
      completeText(user, 'agent.headline', { messages: [{ role: 'user', content: `prompt ${CANARY}` }] }),
    ).rejects.toMatchObject({ name: 'DeferredAgentJobError', reason: 'DAILY_MODEL_BUDGET' });
  } finally {
    await flushObservability();
    setModelResolveOverride(null);
  }
  expect(model.state.callCount).toBe(0);
  const item = captured.items().find((entry) => entry.trace?.executionStatus === 'budget_exhausted');
  expect(item?.trace?.executionStatus).toBe('budget_exhausted');
  expect(traceError(item)).toMatchObject({
    code: 'VITAL_DEFERRED',
    reason: 'DAILY_MODEL_BUDGET',
    requestStage: 'admission_rejected',
    details: { reason: 'DAILY_MODEL_BUDGET', nextAttemptAt: nextAttemptAt.toISOString() },
  });
  expect(traceError(item)).not.toHaveProperty('stack');
  const generation = item?.spans?.find((span) => span.kind === 'generation');
  const agent = item?.spans?.find((span) => span.kind === 'agent');
  expect(agent).toMatchObject({ name: 'agent.headline', parentSpanId: null });
  expect(generation?.parentSpanId).toBe(agent?.spanId);
  expect(generation).toMatchObject({
    status: 'failed',
    attributes: { deliveryState: 'not-sent', requestStage: 'admission_rejected' },
  });
  expect(generation?.attributes).not.toHaveProperty('usage');
  expect(generation?.attributes?.physicalAttempts).toEqual([{ physicalAttemptIndex: 1 }]);
  expect(spanError(generation)).toMatchObject({
    reason: 'DAILY_MODEL_BUDGET',
    requestStage: 'admission_rejected',
    details: { nextAttemptAt: nextAttemptAt.toISOString() },
  });
  const outbound = captured.bytes.join('\n');
  expect(outbound).toContain('"executionStatus":"budget_exhausted"');
  expect(outbound).not.toContain(CANARY);
  expect(outbound).not.toContain(user.id);
});

it('reports budget exhaustion, correlation, and a not-sent generation span for an agent turn', async () => {
  const captured = installTraceCapture();
  const nextAttemptAt = new Date('2030-01-02T16:00:00.000Z');
  const { DeferredAgentJobError } = await import('../../src/agent/job-runtime.js');
  mocks.begin.mockRejectedValue(new DeferredAgentJobError('DAILY_MODEL_BUDGET', nextAttemptAt));
  const { ModelTrace } = await import('../../src/llm/observability.js');
  const { trackedModel } = await import('../../src/llm/model-transport.js');
  const { runHostTurn, closeRuntime } = await import('../../src/agent/runtime-host.js');
  const { encryptSecret } = await import('../../src/llm/crypto.js');
  const model = scriptedModel();
  const canary = CANARY;
  const userId = 'raw-private-user-id';
  const trace = new ModelTrace('agent.headline', userId, [canary], true);
  const bound = trackedModel({
    userId,
    capability: 'agent.headline',
    timezone: 'UTC',
    trace,
    resolved: {
      apiKey: canary,
      bound: model.bound,
      route: { providerId: 'saved', model: 'faux-1' },
      stored: {
        id: 'saved',
        providerId: 'custom',
        label: 'test',
        apiKeyEnc: encryptSecret(canary),
        models: ['faux-1'],
      },
      model: { id: 'faux-1', cost: { input: 1, output: 1, cacheRead: 1, cacheWrite: 1 } },
    },
  });
  try {
    await expect(
      runHostTurn({
        name: 'proposal-budget',
        model: bound,
        instructions: `system ${canary}`,
        prompt: `prompt ${canary}`,
        tools: [],
        trace,
        timeoutMs: 1000,
      }),
    ).rejects.toMatchObject({ name: 'DeferredAgentJobError', reason: 'DAILY_MODEL_BUDGET' });
  } finally {
    await closeRuntime();
  }
  expect(model.state.callCount).toBe(0);
  const item = captured.items().find((entry) => entry.trace?.executionStatus === 'budget_exhausted');
  expect(item?.trace?.hostSessionId).toEqual(expect.any(String));
  expect(item?.trace?.hostRunId).toEqual(expect.any(String));
  expect(item?.trace?.hostSessionId).not.toBe(item?.trace?.hostRunId);
  expect(traceError(item)).toMatchObject({
    code: 'VITAL_DEFERRED',
    reason: 'DAILY_MODEL_BUDGET',
    requestStage: 'admission_rejected',
    details: { nextAttemptAt: nextAttemptAt.toISOString() },
  });
  const generation = item?.spans?.find((span) => span.kind === 'generation');
  expect(generation).toMatchObject({
    status: 'failed',
    attributes: { deliveryState: 'not-sent', requestStage: 'admission_rejected' },
  });
  expect(spanError(generation)?.reason).toBe('DAILY_MODEL_BUDGET');
  expect(spanError(generation)?.requestStage).toBe('admission_rejected');
  const outbound = captured.bytes.join('\n');
  expect(outbound).toContain('"executionStatus":"budget_exhausted"');
  expect(outbound).not.toContain(canary);
  expect(outbound).not.toContain(userId);
  expect(item?.trace?.inputRef?.body).toBe('prompt [REDACTED]');
});

it('records a dispatched model failure and scrubs a decrypted key out of the error', async () => {
  const captured = installTraceCapture();
  const { initializeObservability, flushObservability } = await import('../../src/llm/observability.js');
  const { completeText, setModelResolveOverride } = await import('../../src/llm/models.js');
  const model = await routedModel();
  const failure = new Error(`provider exploded ${CANARY}`);
  Object.assign(failure, {
    details: { nextAttemptAt: `retry ${CANARY}`, vendorBody: `raw ${CANARY}`, httpStatus: 503 },
  });
  model.setResponses([failure]);
  initializeObservability('vital-api');
  try {
    await expect(
      completeText({ id: 'raw-private-user-id', timezone: 'UTC' } as User, 'agent.headline', {
        messages: [{ role: 'user', content: `prompt ${CANARY}` }],
      }),
    ).rejects.toMatchObject({ status: 502, code: 'LLM_UNAVAILABLE' });
  } finally {
    await flushObservability();
    setModelResolveOverride(null);
  }
  expect(model.state.callCount).toBe(1);
  const item = captured.items().find((entry) => entry.trace?.executionStatus === 'failed');
  expect(traceError(item)).toMatchObject({
    message: 'provider exploded [REDACTED]',
    requestStage: 'dispatched',
    details: { nextAttemptAt: 'retry [REDACTED]', httpStatus: 503 },
  });
  expect(traceError(item)).not.toHaveProperty('stack');
  expect(JSON.stringify(traceError(item))).not.toContain('vendorBody');
  const generation = item?.spans?.find((span) => span.kind === 'generation');
  expect(generation).toMatchObject({
    status: 'failed',
    attributes: { deliveryState: 'may-have-been-sent', requestStage: 'dispatched' },
  });
  expect(generation?.attributes).not.toHaveProperty('usage');
  expect(generation?.attributes?.physicalAttempts).toEqual([{ physicalAttemptIndex: 1 }]);
  expect(spanError(generation)?.message).toBe('provider exploded [REDACTED]');
  const outbound = captured.bytes.join('\n');
  expect(outbound).not.toContain(CANARY);
  expect(outbound).toContain('[REDACTED]');
});

it('puts the sanitized tool error on the failed tool span and correlates the host turn', async () => {
  const captured = installTraceCapture();
  const { ModelTrace } = await import('../../src/llm/observability.js');
  const { runHostTurn, closeRuntime } = await import('../../src/agent/runtime-host.js');
  const model = scriptedModel();
  model.setResponses([modelResult(toolCall('explode', {}))]);
  const userId = 'raw-private-user-id';
  const trace = new ModelTrace('agent.tool', userId, [CANARY], true, 'ximing');
  const tool = {
    name: 'explode',
    version: '1',
    description: 'fail on purpose',
    effect: 'none',
    inputSchema: {
      '~standard': {
        version: 1 as const,
        vendor: 'vital-test',
        validate: (value: unknown) => ({ value }),
      },
    },
    execute() {
      throw new AppError(500, 'LLM_UNAVAILABLE', `tool failed ${CANARY}`, {
        nextAttemptAt: CANARY,
        vendorBody: `raw ${CANARY}`,
      });
    },
  } as ToolDefinition;
  try {
    await runHostTurn({
      name: 'tool-failure',
      model: model.bound,
      instructions: 'system',
      prompt: `prompt ${CANARY}`,
      tools: [tool],
      trace,
      timeoutMs: 1000,
    });
  } catch {
    // The host rethrows after the trace is sealed.
  } finally {
    await closeRuntime();
  }
  const item = captured.items().at(-1);
  expect(item?.trace?.tags).toEqual(expect.arrayContaining(['vital', 'ximing']));
  expect(item?.trace?.hostSessionId).toEqual(expect.any(String));
  expect(item?.trace?.hostRunId).toEqual(expect.any(String));
  expect(item?.trace?.hostSessionId?.length).toBeGreaterThan(0);
  const failedTool = item?.spans?.find((span) => span.kind === 'tool' && span.status === 'failed');
  expect(spanError(failedTool)).toMatchObject({
    code: 'LLM_UNAVAILABLE',
    message: 'tool failed [REDACTED]',
    details: { httpStatus: 500, nextAttemptAt: '[REDACTED]' },
  });
  expect(spanError(failedTool)).not.toHaveProperty('stack');
  expect(JSON.stringify(spanError(failedTool))).not.toContain('vendorBody');
  const outbound = captured.bytes.join('\n');
  expect(outbound).not.toContain(CANARY);
  expect(outbound).toContain('[REDACTED]');
  expect(outbound).not.toContain(userId);
});

it('hangs a nested task parse from the tool span of the same agent tree', async () => {
  const captured = installTraceCapture();
  const { ModelTrace } = await import('../../src/llm/observability.js');
  const { runHostTurn, closeRuntime } = await import('../../src/agent/runtime-host.js');
  const { completeText, setModelResolveOverride } = await import('../../src/llm/models.js');
  const { trackedModel } = await import('../../src/llm/model-transport.js');
  const { encryptSecret } = await import('../../src/llm/crypto.js');
  const userId = 'raw-private-user-id';
  const canary = CANARY;
  const chat = scriptedModel();
  chat.setResponses([
    modelResult(toolCall('tasks.create_from_text', { text: '买牛奶' })),
    modelResult('已创建'),
  ]);
  const parser = scriptedModel();
  parser.setResponses([modelResult('{"title":"买牛奶"}')]);
  const provider = {
    id: 'saved',
    providerId: 'custom',
    label: 'test',
    apiKeyEnc: encryptSecret(canary),
    models: ['faux-1'],
  };
  mocks.store.mockResolvedValue({
    providers: [provider],
    routing: { 'task.parse': { providerId: provider.id, model: 'faux-1' } },
  });
  setModelResolveOverride((stored, route, apiKey) => ({
    stored,
    route,
    apiKey,
    bound: parser.bound,
    model: { id: route.model, cost: { input: 1, output: 1, cacheRead: 1, cacheWrite: 1 } },
  }));
  const trace = new ModelTrace('agent.chat', userId, [canary], true);
  const model = trackedModel({
    userId,
    capability: 'agent.chat',
    timezone: 'UTC',
    trace,
    resolved: {
      apiKey: canary,
      bound: chat.bound,
      route: { providerId: provider.id, model: 'faux-1' },
      stored: provider,
      model: { id: 'faux-1', cost: { input: 1, output: 1, cacheRead: 1, cacheWrite: 1 } },
    },
  });
  const tool = {
    name: 'tasks.create_from_text',
    version: '1',
    description: '创建待办',
    effect: 'none',
    inputSchema: {
      '~standard': {
        version: 1 as const,
        vendor: 'vital-test',
        validate: (value: unknown) => ({ value }),
      },
    },
    async execute() {
      await completeText({ id: userId, timezone: 'UTC' } as User, 'task.parse', {
        messages: [{ role: 'user', content: '买牛奶' }],
        json: true,
      });
      return { created: true };
    },
  } as ToolDefinition;
  try {
    const outcome = await runHostTurn({
      name: 'agent.chat',
      model,
      instructions: 'system',
      prompt: `创建 ${canary}`,
      tools: [tool],
      trace,
      timeoutMs: 1000,
    });
    expect(outcome.status).toBe('completed');
  } finally {
    await closeRuntime();
    setModelResolveOverride(null);
  }
  expect(parser.state.callCount).toBe(1);
  const trees = captured.items().filter((item) => item.spans?.some((span) => span.kind === 'agent'));
  expect(trees).toHaveLength(1);
  const spans = trees[0]?.spans ?? [];
  const agent = spans.find((span) => span.kind === 'agent');
  const toolSpan = spans.find((span) => span.kind === 'tool');
  const parse = spans.find((span) => span.kind === 'generation' && span.name === 'task.parse');
  const chatSpans = spans.filter((span) => span.kind === 'generation' && span.name === 'agent.chat');
  expect(agent).toMatchObject({ name: 'agent.chat', parentSpanId: null });
  expect(toolSpan?.parentSpanId).toBe(agent?.spanId);
  expect(parse?.parentSpanId).toBe(toolSpan?.spanId);
  expect(chatSpans.length).toBeGreaterThan(0);
  for (const span of chatSpans) expect(span.parentSpanId).toBe(agent?.spanId);
  expect(spans.filter((span) => span.kind === 'generation')).toHaveLength(chatSpans.length + 1);
});

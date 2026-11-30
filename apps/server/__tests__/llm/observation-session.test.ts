import { gunzipSync } from 'node:zlib';
import { randomUUID } from 'node:crypto';
import { afterEach, expect, it, vi } from 'vitest';
import type { ToolDefinition } from '@soiljs/agent';
import type { ChatContext } from '@vital/dto';
import type { AgentJobRow, User } from '../../src/db/schema.js';
import { modelResult, scriptedModel, toolCall } from '../helpers/models.js';

const mocks = vi.hoisted(() => ({
  store: vi.fn(),
  begin: vi.fn(() => Promise.resolve(() => Promise.resolve())),
  insert: vi.fn(() => Promise.resolve('assistant-message')),
  list: vi.fn(() => Promise.resolve([])),
}));
vi.mock('../../src/llm/telemetry.js', () => ({
  beginModelCall: () => mocks.begin(),
}));
vi.mock('../../src/llm/store.js', () => ({ loadLlmStore: mocks.store }));
vi.mock('../../src/agent/executions.service.js', () => ({
  executionContext: () => ({}),
  withExecution: (_input: unknown, fn: () => unknown) => fn(),
  skipExecution: () => {},
  executionResult: () => {},
}));
vi.mock('../../src/agent/chat/store.js', async (importOriginal) => {
  const actual = (await importOriginal()) as Record<string, unknown>;
  return { ...actual, insertChatMessage: mocks.insert, listChatMessages: mocks.list };
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  vi.resetModules();
  mocks.begin.mockReset();
  mocks.begin.mockImplementation(() => Promise.resolve(() => Promise.resolve()));
  mocks.store.mockReset();
  mocks.insert.mockReset();
  mocks.insert.mockImplementation(() => Promise.resolve('assistant-message'));
  mocks.list.mockReset();
  mocks.list.mockImplementation(() => Promise.resolve([]));
});

interface IngestItem {
  externalTraceId?: string;
  updateId: string;
  revision: number;
  trace?: {
    name?: string;
    sessionNamespace?: string | null;
    sessionId?: string | null;
    hostSessionId?: string | null;
    hostRunId?: string | null;
    metadata?: Record<string, unknown> | null;
  };
}
function installTraceCapture() {
  const batches: { items: IngestItem[] }[] = [];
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
  return { items: () => batches.flatMap((batch) => batch.items) };
}

const page: ChatContext = { section: 'today', visibleTaskIds: [], visibleTruncated: false };
const quietSink = { token() {}, tool() {}, done() {}, error() {} };

async function boot() {
  const captured = installTraceCapture();
  const observability = await import('../../src/llm/observability.js');
  const { runProposalPass, runWithCritic } = await import('../../src/agent/harness.js');
  const { setModelResolveOverride } = await import('../../src/llm/models.js');
  const { runHostTurn, closeRuntime } = await import('../../src/agent/runtime-host.js');
  const { config } = await import('../../src/config.js');
  const { encryptSecret } = await import('../../src/llm/crypto.js');
  const { submitHeadlineTool } = await import('../../src/agent/tools.js');
  const { runChatTurn } = await import('../../src/agent/chat/loop.js');
  const { ModelTrace } = observability;
  const model = scriptedModel();
  const provider = {
    id: 'provider',
    providerId: 'custom',
    label: 'test',
    apiKeyEnc: encryptSecret('secret'),
    models: ['faux-1'],
  };
  mocks.store.mockResolvedValue({
    providers: [provider],
    routing: { default: { providerId: provider.id, model: 'faux-1' } },
  });
  setModelResolveOverride((stored, route, apiKey) => ({
    stored,
    route,
    apiKey,
    bound: model.bound,
    model: { id: route.model, cost: { input: 1, output: 1, cacheRead: 1, cacheWrite: 1 } },
  }));
  observability.initializeObservability('vital-api');
  const criticWas = config.AGENT_CRITIC_ENABLED;
  const user = { id: 'raw-private-user-id', timezone: 'UTC', displayName: 'ximing' } as User;
  const proposal = {
    user,
    capability: 'agent.headline' as const,
    systemPrompt: 'system',
    userPrompt: 'user',
    makeTool: submitHeadlineTool,
  };
  return {
    captured,
    model,
    user,
    config,
    proposal,
    runProposalPass,
    runWithCritic,
    runChatTurn,
    runHostTurn,
    ModelTrace,
    runWithObservationSession: observability.runWithObservationSession,
    currentObservationSession: observability.currentObservationSession,
    async close() {
      config.AGENT_CRITIC_ENABLED = criticWas;
      setModelResolveOverride(null);
      await closeRuntime();
    },
  };
}

function headline(text = 'first') {
  return modelResult(toolCall('submit_headline', { headline: text, suggestion: '' }));
}
function job(id: string): AgentJobRow {
  return { id } as AgentJobRow;
}

it('keeps proposal and critic on one job session with distinct trace and host ids', async () => {
  const ctx = await boot();
  const jobId = '11111111-1111-4111-8111-111111111111';
  ctx.config.AGENT_CRITIC_ENABLED = true;
  ctx.model.setResponses([headline('draft'), headline('reviewed')]);
  try {
    const result = await ctx.runWithCritic({ ...ctx.proposal, job: job(jobId) });
    expect(result?.args).toMatchObject({ headline: 'reviewed' });
    expect(ctx.currentObservationSession()).toBeUndefined();
  } finally {
    await ctx.close();
  }
  const items = ctx.captured.items();
  expect(items).toHaveLength(2);
  expect(new Set(items.map((item) => item.externalTraceId)).size).toBe(2);
  expect(items.map((item) => item.trace?.name).sort()).toEqual(['agent.critic', 'agent.headline']);
  expect(new Set(items.map((item) => item.trace?.hostSessionId)).size).toBe(2);
  expect(new Set(items.map((item) => item.trace?.hostRunId)).size).toBe(2);
  for (const item of items) {
    expect(item.trace?.sessionNamespace).toBe('vital.job');
    expect(item.trace?.sessionId).toBe(jobId);
    expect(item.trace?.hostSessionId).toEqual(expect.any(String));
    expect(item.trace?.hostRunId).toEqual(expect.any(String));
    expect(item.trace?.hostSessionId).not.toBe(jobId);
    expect(item.trace?.hostRunId).not.toBe(jobId);
    expect(item.trace?.hostSessionId).not.toBe(item.trace?.sessionId);
    expect(item.trace?.metadata).toMatchObject({ jobId });
    expect(item.trace?.metadata?.userId).not.toBe(ctx.user.id);
  }
});

it('does not mix concurrent jobs', async () => {
  const ctx = await boot();
  const jobA = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  const jobB = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  const other = { ...ctx.user, id: 'other-private-user' } as User;
  ctx.config.AGENT_CRITIC_ENABLED = true;
  ctx.model.setResponses([headline(), headline(), headline(), headline()]);
  try {
    await Promise.all([
      ctx.runWithCritic({ ...ctx.proposal, job: job(jobA) }),
      ctx.runWithCritic({
        ...ctx.proposal,
        user: other,
        job: job(jobB),
      }),
    ]);
  } finally {
    await ctx.close();
  }
  const items = ctx.captured.items();
  const group = (id: string) => items.filter((item) => item.trace?.sessionId === id);
  expect(group(jobA)).toHaveLength(2);
  expect(group(jobB)).toHaveLength(2);
  expect(items.every((item) => item.trace?.sessionNamespace === 'vital.job')).toBe(true);
  expect(group(jobA).every((item) => item.trace?.metadata?.jobId === jobA)).toBe(true);
  expect(group(jobB).every((item) => item.trace?.metadata?.jobId === jobB)).toBe(true);
  expect(new Set(items.map((item) => item.externalTraceId)).size).toBe(4);
});

it('still labels the proposal when the critic is off', async () => {
  const ctx = await boot();
  const jobId = '22222222-2222-4222-8222-222222222222';
  ctx.config.AGENT_CRITIC_ENABLED = false;
  ctx.model.setResponses([headline('only')]);
  try {
    const result = await ctx.runWithCritic({ ...ctx.proposal, job: job(jobId) });
    expect(result?.args).toMatchObject({ headline: 'only' });
    expect(ctx.model.state.callCount).toBe(1);
  } finally {
    await ctx.close();
  }
  const items = ctx.captured.items();
  expect(items).toHaveLength(1);
  expect(items[0]?.trace?.name).toBe('agent.headline');
  expect(items[0]?.trace?.sessionNamespace).toBe('vital.job');
  expect(items[0]?.trace?.sessionId).toBe(jobId);
  expect(items[0]?.trace?.hostRunId).not.toBe(jobId);
});

it('gives a jobless critic pair its own harness session', async () => {
  const ctx = await boot();
  ctx.config.AGENT_CRITIC_ENABLED = true;
  ctx.model.setResponses([headline(), headline(), headline(), headline()]);
  try {
    await ctx.runWithCritic({ ...ctx.proposal, job: {} as AgentJobRow });
    await ctx.runWithCritic({ ...ctx.proposal, job: {} as AgentJobRow });
  } finally {
    await ctx.close();
  }
  const items = ctx.captured.items();
  expect(items).toHaveLength(4);
  const sessionIds = [...new Set(items.map((item) => item.trace?.sessionId))];
  expect(sessionIds).toHaveLength(2);
  for (const sessionId of sessionIds) {
    expect(sessionId).toEqual(expect.any(String));
    expect(sessionId).not.toBe(ctx.user.id);
    expect(sessionId).not.toBe('agent.headline');
    const group = items.filter((item) => item.trace?.sessionId === sessionId);
    expect(group).toHaveLength(2);
    expect(group.every((item) => item.trace?.sessionNamespace === 'vital.harness')).toBe(true);
    expect(group.map((item) => item.trace?.name).sort()).toEqual(['agent.critic', 'agent.headline']);
    expect(new Set(group.map((item) => item.externalTraceId)).size).toBe(2);
  }
});

it('leaves a standalone proposal out of an observation session', async () => {
  const ctx = await boot();
  ctx.model.setResponses([headline()]);
  try {
    const result = await ctx.runProposalPass(ctx.proposal);
    expect(result?.args).toMatchObject({ headline: 'first' });
  } finally {
    await ctx.close();
  }
  const items = ctx.captured.items();
  expect(items).toHaveLength(1);
  expect(items[0]?.trace?.sessionNamespace ?? null).toBeNull();
  expect(items[0]?.trace?.sessionId ?? null).toBeNull();
  expect(items[0]?.trace?.hostSessionId).toEqual(expect.any(String));
  expect(items[0]?.trace?.hostRunId).toEqual(expect.any(String));
  expect(items[0]?.trace?.hostRunId).not.toBe(items[0]?.trace?.hostSessionId);
});

it('reuses the chat session across turns and isolates conversations', async () => {
  const ctx = await boot();
  const convA = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
  const convB = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
  const msgA1 = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
  const msgA2 = 'ffffffff-ffff-4fff-8fff-ffffffffffff';
  const msgB = '99999999-9999-4999-8999-999999999999';
  ctx.model.setResponses([modelResult('甲'), modelResult('乙'), modelResult('甲2')]);
  const turn = (conversationId: string, userMessageId: string, text: string) =>
    ctx.runChatTurn({
      userId: ctx.user.id,
      conversationId,
      userMessageId,
      text,
      timezone: 'UTC',
      displayName: 'ximing',
      page,
      signal: new AbortController().signal,
      sink: quietSink,
    });
  try {
    await Promise.all([turn(convA, msgA1, '甲'), turn(convB, msgB, '乙')]);
    await turn(convA, msgA2, '再来');
    expect(ctx.currentObservationSession()).toBeUndefined();
  } finally {
    await ctx.close();
  }
  const items = ctx.captured.items();
  expect(items).toHaveLength(3);
  expect(items.every((item) => item.trace?.name === 'agent.chat')).toBe(true);
  const inA = items.filter((item) => item.trace?.sessionId === convA);
  const inB = items.filter((item) => item.trace?.sessionId === convB);
  expect(inA).toHaveLength(2);
  expect(inB).toHaveLength(1);
  expect(inA.every((item) => item.trace?.sessionNamespace === 'vital.chat')).toBe(true);
  expect(inB[0]?.trace?.sessionNamespace).toBe('vital.chat');
  expect(new Set(inA.map((item) => item.trace?.hostSessionId)).size).toBe(2);
  expect(new Set(inA.map((item) => item.trace?.hostRunId)).size).toBe(2);
  expect(inA.map((item) => item.trace?.metadata?.messageId).sort()).toEqual([msgA1, msgA2].sort());
  expect(inB[0]?.trace?.metadata?.messageId).toBe(msgB);
  for (const item of items) {
    expect(item.trace?.metadata?.conversationId).toBe(item.trace?.sessionId);
    expect(item.trace?.hostRunId).not.toBe(item.trace?.metadata?.messageId);
    expect(item.trace?.hostRunId).not.toBe(item.trace?.sessionId);
    expect(item.trace?.hostSessionId).not.toBe(item.trace?.sessionId);
    expect(item.trace?.metadata?.userId).not.toBe(ctx.user.id);
  }
  expect(new Set(items.map((item) => item.externalTraceId)).size).toBe(3);
});

it('inherits the chat session for a proposal opened inside the turn', async () => {
  const ctx = await boot();
  const conversationId = 'abababab-abab-4aba-8aba-abababababab';
  const messageId = 'cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd';
  ctx.model.setResponses([modelResult(toolCall('open_proposal', {})), headline('nested')]);
  const tool = {
    name: 'open_proposal',
    version: '1',
    description: 'open a nested proposal',
    effect: 'none',
    terminatesTurn: true,
    inputSchema: {
      '~standard': {
        version: 1 as const,
        vendor: 'vital-test',
        validate: (value: unknown) => ({ value }),
      },
    },
    async execute() {
      await ctx.runProposalPass(ctx.proposal);
      return { accepted: true };
    },
  } as ToolDefinition;
  try {
    await ctx.runWithObservationSession(
      {
        namespace: 'vital.chat',
        sessionId: conversationId,
        metadata: { conversationId, messageId },
      },
      async () => {
        const trace = new ctx.ModelTrace('agent.chat', ctx.user.id, ['secret'], true, 'ximing');
        await ctx.runHostTurn({
          name: 'vital-chat',
          model: ctx.model.bound,
          instructions: 'system',
          prompt: 'user',
          tools: [tool],
          trace,
          timeoutMs: 5_000,
        });
      },
    );
    expect(ctx.currentObservationSession()).toBeUndefined();
  } finally {
    await ctx.close();
  }
  const items = ctx.captured.items();
  expect(items.map((item) => item.trace?.name).sort()).toEqual(['agent.chat', 'agent.headline']);
  expect(new Set(items.map((item) => item.externalTraceId)).size).toBe(2);
  expect(new Set(items.map((item) => item.trace?.hostSessionId)).size).toBe(2);
  for (const item of items) {
    expect(item.trace?.sessionNamespace).toBe('vital.chat');
    expect(item.trace?.sessionId).toBe(conversationId);
    expect(item.trace?.metadata).toMatchObject({ conversationId, messageId });
    expect(item.trace?.hostSessionId).not.toBe(conversationId);
    expect(item.trace?.hostRunId).not.toBe(messageId);
    expect(item.trace?.hostRunId).not.toBe(conversationId);
  }
});

it('keeps an outer chat session when a job critic runs inside it', async () => {
  const ctx = await boot();
  const conversationId = '12121212-1212-4121-8121-121212121212';
  const messageId = '34343434-3434-4343-8343-343434343434';
  const jobId = '56565656-5656-4565-8565-565656565656';
  ctx.config.AGENT_CRITIC_ENABLED = true;
  ctx.model.setResponses([headline('draft'), headline('reviewed')]);
  try {
    const result = await ctx.runWithObservationSession(
      {
        namespace: 'vital.chat',
        sessionId: conversationId,
        metadata: { conversationId, messageId },
      },
      () => ctx.runWithCritic({ ...ctx.proposal, job: job(jobId) }),
    );
    expect(result?.args).toMatchObject({ headline: 'reviewed' });
  } finally {
    await ctx.close();
  }
  const items = ctx.captured.items();
  expect(items).toHaveLength(2);
  for (const item of items) {
    expect(item.trace?.sessionNamespace).toBe('vital.chat');
    expect(item.trace?.sessionId).toBe(conversationId);
    expect(item.trace?.sessionId).not.toBe(jobId);
    expect(item.trace?.metadata).toMatchObject({ conversationId, messageId, jobId });
    expect(item.trace?.hostRunId).not.toBe(jobId);
  }
});

it('does not invent a trace for a chat shortcut or an unconfigured model', async () => {
  const ctx = await boot();
  const errors: string[] = [];
  const sink = { ...quietSink, error(code: string) { errors.push(code); } };
  try {
    await ctx.runChatTurn({
      userId: ctx.user.id,
      conversationId: '77777777-7777-4777-8777-777777777777',
      userMessageId: '88888888-8888-4888-8888-888888888888',
      text: '把这些拆成里程碑',
      timezone: 'UTC',
      page,
      signal: new AbortController().signal,
      sink,
    });
    expect(ctx.model.state.callCount).toBe(0);
    mocks.store.mockResolvedValue({ providers: [], routing: {} });
    await ctx.runChatTurn({
      userId: ctx.user.id,
      conversationId: '77777777-7777-4777-8777-777777777777',
      userMessageId: '88888888-8888-4888-8888-888888888888',
      text: '你好',
      timezone: 'UTC',
      page,
      signal: new AbortController().signal,
      sink,
    });
  } finally {
    await ctx.close();
  }
  expect(ctx.captured.items()).toEqual([]);
  expect(errors).toEqual(['LLM_NOT_CONFIGURED']);
  expect(ctx.model.state.callCount).toBe(0);
});

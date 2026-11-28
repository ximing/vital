import { afterAll, afterEach, beforeAll, beforeEach, expect, it } from 'vitest';
import type { FastifyInstance } from 'fastify';
import { buildFastify } from '../../src/app.js';
import { setModelResolveOverride } from '../../src/llm/models.js';
import { runChatTurn } from '../../src/agent/chat/loop.js';
import { beginUserTurn, listChatMessages } from '../../src/agent/chat/store.js';
import { createTask, getTask } from '../../src/tasks/tasks.service.js';
import { resetDb } from '../helpers/db.js';
import { injectJson } from '../helpers/http.js';
import { inboxId, registerUser } from '../helpers/session.js';
import { modelResult, scriptedModel, toolCall } from '../helpers/models.js';
import { DeferredAgentJobError } from '../../src/agent/job-runtime.js';
import { hostControl } from '../../src/llm/host-control.js';

let app: FastifyInstance;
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
const page = { section: 'today', visibleTaskIds: [] as string[], visibleTruncated: false };
async function setup() {
  const user = await registerUser(app);
  const added = await injectJson(app, {
    method: 'POST',
    url: '/api/v1/llm/providers',
    token: user.token,
    payload: {
      providerId: 'custom',
      label: 'offline',
      baseUrl: 'https://offline.invalid/v1',
      apiKey: 'test-key',
      models: ['faux-1'],
    },
  });
  const providerId = added.json().providers[0].id as string;
  await injectJson(app, {
    method: 'PUT',
    url: '/api/v1/llm/routing',
    token: user.token,
    payload: { routing: { default: { providerId, model: 'faux-1' } } },
  });
  const model = scriptedModel();
  setModelResolveOverride((stored, route, apiKey) => ({
    stored,
    route,
    apiKey,
    bound: model.bound,
    model: { id: route.model, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } },
  }));
  return { user, model };
}
it('streams token/tool/done SSE, persists full undo details, and applies just one mutation in a batch', async () => {
  const { user, model } = await setup();
  const task = await createTask(user.id, {
    title: 'before',
    listId: await inboxId(app, user.token),
  });
  model.setResponses([
    modelResult([
      toolCall('tasks.patch', { taskId: task.id, title: 'first' }),
      toolCall('tasks.patch', { taskId: task.id, title: 'second' }),
    ]),
    modelResult('已修改'),
  ]);
  const response = await injectJson(app, {
    method: 'POST',
    url: '/api/v1/agent/chat/messages',
    token: user.token,
    payload: { text: '修改这条', context: page },
  });
  expect(response.body).toContain('event: token');
  expect(response.body).toContain('event: tool');
  expect(response.body).toContain('event: done');
  expect(response.body).toContain('needs_input');
  expect((await getTask(user.id, task.id)).title).toBe('first');
  const history = await injectJson(app, {
    method: 'GET',
    url: '/api/v1/agent/chat',
    token: user.token,
  });
  expect(JSON.stringify(history.json())).toContain('previous');
  model.setResponses([modelResult('下一轮')]);
  const next = await injectJson(app, {
    method: 'POST',
    url: '/api/v1/agent/chat/messages',
    token: user.token,
    payload: { text: '继续', context: page },
  });
  expect(next.statusCode).toBe(200);
  expect(next.body).toContain('event: done');
});
it('persists streamed partial text on disconnect', async () => {
  const { user, model } = await setup();
  const turn = await beginUserTurn(user.id, 'test');
  model.bound.stream = async function* (request) {
    yield { type: 'text.delta', delta: '保留这段' };
    await new Promise<void>((resolve) => {
      request.signal?.addEventListener(
        'abort',
        () => {
          resolve();
        },
        { once: true },
      );
    });
    request.signal?.throwIfAborted();
  };
  const controller = new AbortController();
  await runChatTurn({
    userId: user.id,
    conversationId: turn.conversationId,
    userMessageId: turn.messageId,
    text: 'test',
    timezone: turn.timezone,
    page,
    signal: controller.signal,
    sink: {
      token() {
        controller.abort();
      },
      tool() {},
      done() {},
      error() {},
    },
  });
  const history = await listChatMessages(user.id, turn.conversationId);
  expect(history.find((message) => message.role === 'assistant')?.text).toBe('保留这段');
});
it('propagates a structured deferral from runChatTurn', async () => {
  const { user, model } = await setup();
  const turn = await beginUserTurn(user.id, 'test');
  const error = new DeferredAgentJobError('DAILY_MODEL_BUDGET', new Date('2030-01-01'));
  model.bound.stream = () => ({
    [Symbol.asyncIterator]: () => ({ next: () => Promise.reject(hostControl(error) as Error) }),
  });
  await expect(
    runChatTurn({
      userId: user.id,
      conversationId: turn.conversationId,
      userMessageId: turn.messageId,
      text: 'test',
      timezone: turn.timezone,
      page,
      signal: new AbortController().signal,
      sink: { token() {}, tool() {}, done() {}, error() {} },
    }),
  ).rejects.toBeInstanceOf(DeferredAgentJobError);
});

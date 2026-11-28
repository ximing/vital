import { buildFastify } from '../../src/app.js';
import { resetDb } from '../helpers/db.js';
import { registerUser } from '../helpers/session.js';
import type { FastifyInstance } from 'fastify';
import { createServer, type Server } from 'node:http';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { eq } from 'drizzle-orm';
import type { LlmStore, StoredLlmProvider, User } from '../../src/db/schema.js';
import { getDb } from '../../src/db/index.js';
import { userLlmProviders, userLlmRoutes } from '../../src/db/schema.js';
import { encryptSecret } from '../../src/llm/crypto.js';
import {
  completeText,
  bindProvider,
  resolveModelFor,
  setModelResolveOverride,
  testProviderModel,
} from '../../src/llm/models.js';

let app: FastifyInstance;
beforeAll(async () => { app = await buildFastify(); });
afterAll(async () => { await app.close(); });
let server: Server;
let requests: Record<string, unknown>[];
let reject = false;
const stored: StoredLlmProvider = {
  id: 'saved-provider',
  providerId: 'zhipu',
  label: '智谱',
  apiKeyEnc: encryptSecret('test-key'),
  models: ['glm-5.3-flash'],
};
const store: LlmStore = {
  providers: [stored],
  routing: { default: { providerId: stored.id, model: 'glm-5.3-flash' } },
};
const user = {} as User;

async function persistStore(): Promise<void> {
  const db = getDb();
  await db.delete(userLlmRoutes).where(eq(userLlmRoutes.userId, user.id));
  await db.delete(userLlmProviders).where(eq(userLlmProviders.userId, user.id));
  await db.insert(userLlmProviders).values({
    id: stored.id,
    userId: user.id,
    providerId: stored.providerId,
    label: stored.label,
    apiKeyEnc: stored.apiKeyEnc,
    models: stored.models,
    modelParameters: stored.modelParameters ?? null,
    modelPricing: stored.modelPricing ?? null,
  });
  for (const [capability, target] of Object.entries(store.routing)) {
    if (!target) continue;
    await db.insert(userLlmRoutes).values({
      userId: user.id,
      capability,
      providerId: target.providerId,
      model: target.model,
      parameters: target.parameters ?? null,
    });
  }
}

beforeEach(async () => {
  await resetDb();
  user.id = (await registerUser(app)).id;
  requests = [];
  reject = false;
  stored.modelParameters = {};
  store.routing = { default: { providerId: stored.id, model: 'glm-5.3-flash' } };
  await persistStore();
  server = createServer((req, res) => {
    void (async () => {
      let body = '';
      for await (const chunk of req) body += String(chunk);
      const payload = JSON.parse(body) as Record<string, unknown>;
      requests.push(payload);
      if (reject || (payload.thinking as { type?: string } | undefined)?.type !== 'enabled') {
        res.writeHead(reject ? 503 : 400, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: { message: 'Thinking must be enabled' } }));
        return;
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ id: 'test', choices: [{ index: 0,
        message: { role: 'assistant', content: '{"title":"测试"}' }, finish_reason: 'stop' }],
        usage: { prompt_tokens: 10, completion_tokens: 5 } }));
    })().catch(() => {
      res.writeHead(500);
      res.end();
    });
  });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  if (!address || typeof address === 'string') throw new Error('No address');
  const resolved = resolveModelFor(store, 'task.parse');
  if (!resolved) throw new Error('No model');
  setModelResolveOverride((_stored, route, apiKey, json) => ({
    ...resolved,
    route,
    bound: bindProvider({ ..._stored, baseUrl: `http://127.0.0.1:${address.port}/v1` }, route, apiKey, json),
  }));
});

afterEach(async () => {
  setModelResolveOverride(null);
  await new Promise<void>((resolve, rejectClose) =>
    server.close((err) => {
      if (err) rejectClose(err);
      else resolve();
    }),
  );
});

describe('always-thinking models', () => {
  it('enables supported reasoning for task completion', async () => {
    const result = await completeText(user, 'task.parse', {
      messages: [{ role: 'user', content: '测试' }],
      json: true,
    });
    expect(result?.text).toBe('{"title":"测试"}');
    expect(requests[0]).toMatchObject({
      thinking: { type: 'enabled' },
      reasoning_effort: 'low',
      response_format: { type: 'json_object' },
    });
  });
  it('enables supported reasoning for connection tests', async () => {
    await expect(testProviderModel(user.id, stored, 'glm-5.3-flash')).resolves.toEqual({ ok: true });
    expect(requests[0]).toMatchObject({ thinking: { type: 'enabled' }, reasoning_effort: 'low' });
  });
  it('uses saved per-model parameters for tasks and connection tests', async () => {
    stored.modelParameters = {
      'glm-5.3-flash': {
        thinking: { type: 'enabled' },
        reasoning_effort: 'high',
        temperature: 0.4,
        max_tokens: 8192,
        top_p: 0.8,
      },
    };
    await persistStore();
    await completeText(user, 'task.parse', { messages: [{ role: 'user', content: '测试' }] });
    await testProviderModel(user.id, stored, 'glm-5.3-flash');
    for (const request of requests)
      expect(request).toMatchObject({
        thinking: { type: 'enabled' },
        reasoning_effort: 'high',
        temperature: 0.4,
        max_tokens: 8192,
        top_p: 0.8,
      });
  });
  it('lets capability parameters override model defaults', async () => {
    stored.modelParameters = { 'glm-5.3-flash': { reasoning_effort: 'high', temperature: 0.4 } };
    store.routing['task.parse'] = {
      providerId: stored.id,
      model: 'glm-5.3-flash',
      parameters: { reasoning_effort: 'low' },
    };
    await persistStore();
    await completeText(user, 'task.parse', { messages: [{ role: 'user', content: '测试' }] });
    expect(requests[0]).toMatchObject({ reasoning_effort: 'low', temperature: 0.4 });
    delete store.routing['task.parse'];
  });
  it('does not report success when the provider returns an error', async () => {
    reject = true;
    await expect(testProviderModel(user.id, stored, 'glm-5.3-flash')).rejects.toMatchObject({
      code: 'LLM_UNAVAILABLE',
    });
  });
});

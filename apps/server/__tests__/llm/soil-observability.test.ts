import { gunzipSync } from 'node:zlib';
import { randomUUID } from 'node:crypto';
import { afterEach, expect, it, vi } from 'vitest';
import type { User } from '../../src/db/schema.js';
import { modelResult, scriptedModel, toolCall } from '../helpers/models.js';

const mocks = vi.hoisted(() => ({ store: vi.fn() }));
vi.mock('../../src/llm/telemetry.js', () => ({
  beginModelCall: () => Promise.resolve(() => Promise.resolve()),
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
});

it('delivers both channels, scrubs canary credentials, rejects remote commands and uses ephemeral identity', async () => {
  const bytes: string[] = [];
  const batches: { items: { updateId: string; revision: number; spans?: unknown[] }[] }[] = [];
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
      const frame = JSON.parse(data) as { type: string };
      if (frame.type === 'runtime.hello')
        queueMicrotask(() => {
          this.emit('message', {
            data: JSON.stringify({ type: 'runtime.hello_ack', protocolVersion: '1' }),
          });
        });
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
      if (
        (typeof url === 'string' ? url : url instanceof URL ? url.href : url.url).includes(
          '/api/ingest/traces',
        )
      ) {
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
  const firstId = cloud?.runtimeId;
  const user = { id: 'raw-private-user-id', timezone: 'UTC' } as User;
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
  // A fresh memory host must never reuse Channel A's runtime identity.
  const { cloudConnector } = await import('@soiljs/cloud');
  const { openRuntime, memoryStorage } = await import('@soiljs/agent');
  const next = cloudConnector({
    endpoint: 'https://af.aimo.plus',
    token: 'runtime-test',
    ephemeral: true,
  });
  const fresh = await openRuntime({ storage: memoryStorage(), cloud: next });
  expect(next.runtimeId).not.toBe(firstId);
  await next.flush(3000);
  await fresh.close();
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

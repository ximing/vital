import { afterEach, describe, expect, it, vi } from 'vitest';
import type { User, AgentJobRow, LlmStore } from '../../src/db/schema.js';
import { DeferredAgentJobError, LostAgentJobLeaseError } from '../../src/agent/job-runtime.js';
import { completeText, setModelResolveOverride, testProviderModel } from '../../src/llm/models.js';
import { runProposalPass, runWithCritic } from '../../src/agent/harness.js';
import { submitHeadlineTool } from '../../src/agent/tools.js';
import { config } from '../../src/config.js';
import { encryptSecret } from '../../src/llm/crypto.js';
import { ModelError } from '@soiljs/models';
import { AppError } from '../../src/errors.js';
import { modelResult, scriptedModel, toolCall } from '../helpers/models.js';

const mocks = vi.hoisted(() => ({ begin: vi.fn(), store: vi.fn() }));
vi.mock('../../src/llm/telemetry.js', () => ({ beginModelCall: mocks.begin }));
vi.mock('../../src/llm/store.js', () => ({ loadLlmStore: mocks.store }));
vi.mock('../../src/agent/executions.service.js', () => ({
  executionContext: () => ({ userId: 'test-user' }),
  withExecution: (_input: unknown, fn: () => unknown) => fn(),
  skipExecution: () => {},
}));
const user = { id: 'test-user', timezone: 'UTC' } as User;
const store: LlmStore = {
  providers: [
    {
      id: 'provider',
      providerId: 'custom',
      label: 'test',
      apiKeyEnc: encryptSecret('secret'),
      models: ['faux-1'],
    },
  ],
  routing: { default: { providerId: 'provider', model: 'faux-1' } },
};
const originalCritic = config.AGENT_CRITIC_ENABLED;
afterEach(() => {
  setModelResolveOverride(null);
  config.AGENT_CRITIC_ENABLED = originalCritic;
  vi.clearAllMocks();
});
function setup() {
  const model = scriptedModel();
  mocks.store.mockResolvedValue(store);
  mocks.begin.mockResolvedValue(async () => {});
  setModelResolveOverride((stored, route, apiKey) => ({
    stored,
    route,
    apiKey,
    bound: model.bound,
    model: { id: route.model, cost: { input: 1, output: 1, cacheRead: 1, cacheWrite: 1 } },
  }));
  return model;
}
const proposal = {
  user,
  capability: 'agent.headline' as const,
  systemPrompt: 'system',
  userPrompt: 'user',
  makeTool: submitHeadlineTool,
};
describe('typed admission control on every call path', () => {
  it.each(['timeout', 'aborted'] as const)(
    'maps Foundation %s to the established timeout error',
    async (code) => {
      const model = setup();
      model.setResponses([new ModelError({ code, message: 'interrupted' })]);
      await expect(
        completeText(user, 'agent.headline', { messages: [{ role: 'user', content: 'hi' }] }),
      ).rejects.toMatchObject({ status: 504, code: 'LLM_TIMEOUT' });
    },
  );
  it.each([
    new DeferredAgentJobError('DAILY_MODEL_BUDGET', new Date('2030-01-01')),
    new LostAgentJobLeaseError(),
    new AppError(429, 'ADMISSION_LIMIT', 'Admission rejected'),
  ])('completeText, connection test and proposal preserve %s without network', async (error) => {
    const model = setup();
    mocks.begin.mockRejectedValue(error);
    await expect(
      completeText(user, 'agent.headline', { messages: [{ role: 'user', content: 'hi' }] }),
    ).rejects.toBe(error);
    await expect(
      testProviderModel(
        user.id,
        store.providers[0] as NonNullable<(typeof store.providers)[0]>,
        'faux-1',
      ),
    ).rejects.toBe(error);
    await expect(runProposalPass(proposal)).rejects.toBeInstanceOf(error.constructor);
    expect(model.state.callCount).toBe(0);
  });
  it.each([
    new DeferredAgentJobError('DAILY_MODEL_BUDGET', new Date('2030-01-01')),
    new LostAgentJobLeaseError(),
    new AppError(429, 'ADMISSION_LIMIT', 'Admission rejected'),
  ])('critic preserves %s instead of falling back', async (error) => {
    const model = setup();
    config.AGENT_CRITIC_ENABLED = true;
    mocks.begin.mockResolvedValueOnce(async () => {}).mockRejectedValueOnce(error);
    model.setResponses([
      modelResult(toolCall('submit_headline', { headline: 'first', suggestion: '' })),
    ]);
    await expect(runWithCritic({ ...proposal, job: {} as AgentJobRow })).rejects.toBeInstanceOf(
      error.constructor,
    );
    expect(model.state.callCount).toBe(1);
  });
  it('ordinary critic errors retain the first proposal', async () => {
    const model = setup();
    config.AGENT_CRITIC_ENABLED = true;
    model.setResponses([
      modelResult(toolCall('submit_headline', { headline: 'first', suggestion: '' })),
      new Error('offline'),
    ]);
    const result = await runWithCritic({ ...proposal, job: {} as AgentJobRow });
    expect(result?.args).toMatchObject({ headline: 'first' });
  });
});

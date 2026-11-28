import { describe, expect, it } from 'vitest';
import { bindProvider, BUILTIN_PROVIDER_IDS } from '../../src/llm/models.js';
import { costMicrosFromUsage } from '../../src/llm/pricing.js';
import type { LlmParameters } from '@vital/dto';

function bind(providerId: string, parameters: LlmParameters = {}) {
  return bindProvider(
    {
      id: providerId,
      providerId,
      label: providerId,
      apiKeyEnc: '',
      models: ['future-model'],
      ...(providerId === 'custom' ? { baseUrl: 'https://gateway.example/v1' } : {}),
    },
    { providerId, model: 'future-model', parameters },
    'canary-provider-key',
  );
}
describe('Vital native protocol routing', () => {
  it.each([
    ['openai', 'openai/chat'],
    ['anthropic', 'anthropic/messages'],
    ['google', 'gemini/generate-content'],
    ['deepseek', 'deepseek/chat'],
    ['moonshot', 'kimi/chat'],
    ['openrouter', 'openrouter/chat'],
    ['zhipu', 'glm/chat'],
    ['groq', 'openai-compatible/v1/chat'],
    ['mistral', 'openai-compatible/v1/chat'],
    ['xai', 'openai-compatible/v1/chat'],
    ['custom', 'openai-compatible/v1/chat'],
  ])('%s binds arbitrary models using %s', (provider, protocol) => {
    expect(bind(provider ?? '').protocolId).toBe(protocol);
  });
  it('preserves all ten provider IDs', () => {
    expect(BUILTIN_PROVIDER_IDS).toEqual([
      'openai',
      'anthropic',
      'google',
      'deepseek',
      'moonshot',
      'openrouter',
      'groq',
      'mistral',
      'xai',
      'zhipu',
    ]);
  });
  it.each(['openai', 'moonshot', 'groq', 'custom'])(
    '%s preserves native sampling and output fields',
    (provider) => {
      const model = bind(provider, { temperature: 0.5, top_p: 0.9, max_tokens: 512, seed: 42 });
      expect(model.protocolId).toBe('openai-compatible/v1/chat');
      expect(model.encode({ messages: [{ role: 'user', content: 'hi' }] }).body).toMatchObject({
        temperature: 0.5,
        top_p: 0.9,
        max_tokens: 512,
        seed: 42,
      });
    },
  );
  it('requires parameter support on OpenRouter', () => {
    expect(
      bind('openrouter', { temperature: 0.2 }).encode({
        messages: [{ role: 'user', content: 'hi' }],
      }).body,
    ).toMatchObject({ provider: { require_parameters: true } });
  });
  it.each(['apiKey', 'headers', 'baseUrl', 'messages', 'model', 'stream'])(
    'rejects transport-owned native field %s before network',
    (field) => {
      expect(() => bind('custom', { [field]: 'override' })).toThrow();
    },
  );
  it('rejects unsupported strict Anthropic sampling', () => {
    expect(() => bind('anthropic', { temperature: 0.5 })).toThrow();
  });
});
describe('cache-inclusive usage pricing', () => {
  const model = { id: 'priced', cost: { input: 2, output: 4, cacheRead: 1, cacheWrite: 3 } };
  const usage = {
    inputTokens: 100,
    outputTokens: 10,
    cacheReadTokens: 20,
    cacheWriteTokens: 10,
    completeness: 'complete' as const,
  };
  it('subtracts cache subsets once: 70 * 2 + 20 * 1 + 10 * 3 + 10 * 4', () => {
    expect(costMicrosFromUsage(model, usage)).toBe(230);
  });
  it('preserves explicit zero while missing required billing components remain null', () => {
    expect(
      costMicrosFromUsage(model, {
        ...usage,
        inputTokens: 0,
        outputTokens: 0,
        cacheReadTokens: 0,
        cacheWriteTokens: 0,
      }),
    ).toBe(0);
    expect(costMicrosFromUsage(model, { ...usage, inputTokens: null })).toBeNull();
    expect(
      costMicrosFromUsage(model, { ...usage, cacheReadTokens: null, completeness: 'partial' }),
    ).toBeNull();
    expect(
      costMicrosFromUsage(
        { id: 'unknown', cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } },
        usage,
      ),
    ).toBeNull();
  });
});

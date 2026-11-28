import { describe, expect, it } from 'vitest';
import type { LlmStore } from '../../src/db/schema.js';
import { encryptSecret } from '../../src/llm/crypto.js';
import { llmCatalog, resolveModelFor } from '../../src/llm/models.js';

describe('provider model resolution', () => {
  it('offers Zhipu models', () => {
    expect(llmCatalog().find((p) => p.id === 'zhipu')).toMatchObject({
      name: '智谱',
      models: expect.arrayContaining([expect.objectContaining({ id: 'glm-4.7' })]),
    });
  });

  it.each(['zhipu', 'openai', 'anthropic', 'moonshot'])(
    'resolves manually entered models for %s',
    (providerId) => {
      const store: LlmStore = {
        providers: [
          {
            id: 'saved-provider',
            providerId,
            label: providerId,
            apiKeyEnc: encryptSecret('test-key'),
            models: ['future-model'],
          },
        ],
        routing: { default: { providerId: 'saved-provider', model: 'future-model' } },
      };
      const resolved = resolveModelFor(store, 'default');
      expect(resolved?.model.id).toBe('future-model');
      expect(resolved?.bound.baseUrl).toMatch(/^https:\/\//);
      if (providerId === 'zhipu')
        expect(resolved?.bound.baseUrl).toBe('https://open.bigmodel.cn/api/paas/v4');
    },
  );
});

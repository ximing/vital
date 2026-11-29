import { describe, expect, it } from 'vitest';
import type { ModelUsage } from '@soiljs/models';
import type { PricedModel } from '../../src/llm/pricing.js';
import { applyModelPricing, costMicrosFromUsage, modelIsPriced } from '../../src/llm/pricing.js';

function modelWithCost(cost: PricedModel['cost']): PricedModel { return { id: 'm', cost }; }

describe('applyModelPricing', () => {
  it('leaves catalog cost (and tiers) alone when there is no overlay', () => {
    const model = modelWithCost({
      input: 0.15,
      output: 0.6,
      cacheRead: 0.075,
      cacheWrite: 0,
      tiers: [{ inputTokensAbove: 1000, input: 0.3, output: 1.2, cacheRead: 0.15, cacheWrite: 0 }],
    });
    expect(applyModelPricing(model, undefined, 'UTC')).toBe(model);
    expect(modelIsPriced(model)).toBe(true);
  });

  it('flattens an overlay onto catalog fields and drops volume tiers', () => {
    const model = modelWithCost({
      input: 0.15,
      output: 0.6,
      cacheRead: 0.075,
      cacheWrite: 0,
      tiers: [{ inputTokensAbove: 1000, input: 0.3, output: 1.2, cacheRead: 0.15, cacheWrite: 0 }],
    });
    const priced = applyModelPricing(model, { input: 1 }, 'UTC');
    expect(priced).not.toBe(model);
    expect(priced.cost).toEqual({ input: 1, output: 0.6, cacheRead: 0.075, cacheWrite: 0 });
    expect('tiers' in priced.cost).toBe(false);
  });

  it('selects an overnight window in the account timezone', () => {
    const model = modelWithCost({ input: 1, output: 4, cacheRead: 0, cacheWrite: 0 });
    const overlay = {
      windows: [{ start: '22:00', end: '08:00', input: 0.1, output: 0.4 }],
    };
    const night = applyModelPricing(
      model,
      overlay,
      'Asia/Shanghai',
      new Date('2026-01-15T14:30:00.000Z'),
    );
    expect(night.cost).toMatchObject({ input: 0.1, output: 0.4 });
    const day = applyModelPricing(
      model,
      overlay,
      'Asia/Shanghai',
      new Date('2026-01-15T02:00:00.000Z'),
    );
    expect(day).toBe(model);
  });

  it('bills overlay rates against returned tokens even when usage.cost is zero', () => {
    const model = applyModelPricing(
      modelWithCost({ input: 0, output: 0, cacheRead: 0, cacheWrite: 0 }),
      { input: 1, output: 2 },
      'UTC',
    );
    expect(
      costMicrosFromUsage(model, {
        inputTokens: 1_000_000,
        outputTokens: 500_000,
        cacheReadTokens: 0,
        cacheWriteTokens: 0,
        completeness: 'complete',
      }),
    ).toBe(2_000_000);
  });
});

describe('costMicrosFromUsage cache applicability', () => {
  const model = modelWithCost({ input: 2, output: 4, cacheRead: 1, cacheWrite: 3 });
  const applicable: ModelUsage['applicability'] = {
    inputTokens: 'applicable',
    outputTokens: 'applicable',
    cacheReadTokens: 'applicable',
    cacheWriteTokens: 'applicable',
  };

  function observed(
    counters: Pick<ModelUsage, 'inputTokens' | 'outputTokens' | 'cacheReadTokens' | 'cacheWriteTokens' | 'completeness'>,
    applicability: ModelUsage['applicability'],
    basis: ModelUsage['basis'],
  ): ModelUsage {
    return { schemaVersion: 2, observed: true, ...counters, applicability, basis };
  }

  it('prices a GLM success when the write count is not applicable', () => {
    // 80 uncached * 2 + 10 * 4 + 20 read * 1. The null write is omitted.
    expect(
      costMicrosFromUsage(
        model,
        observed(
          {
            inputTokens: 100,
            outputTokens: 10,
            cacheReadTokens: 20,
            cacheWriteTokens: null,
            completeness: 'complete',
          },
          { ...applicable, cacheWriteTokens: 'not_applicable' },
          { protocolId: 'glm/chat', profileId: 'glm.chat', profileVersion: 1 },
        ),
      ),
    ).toBe(220);
  });

  it('skips a not_applicable null cache read instead of subtracting it', () => {
    // 90 uncached * 2 + 10 * 4 + 10 write * 3.
    expect(
      costMicrosFromUsage(
        model,
        observed(
          {
            inputTokens: 100,
            outputTokens: 10,
            cacheReadTokens: null,
            cacheWriteTokens: 10,
            completeness: 'complete',
          },
          { ...applicable, cacheReadTokens: 'not_applicable' },
          { protocolId: 'glm/chat', profileId: 'glm.chat', profileVersion: 1 },
        ),
      ),
    ).toBe(250);
  });

  it('keeps an OpenAI charge unknown when the applicable write count is missing', () => {
    expect(
      costMicrosFromUsage(
        model,
        observed(
          {
            inputTokens: 100,
            outputTokens: 10,
            cacheReadTokens: 0,
            cacheWriteTokens: null,
            completeness: 'partial',
          },
          applicable,
          { protocolId: 'openai/chat', profileId: 'openai.chat', profileVersion: 1 },
        ),
      ),
    ).toBeNull();
  });

  it('keeps an undetermined missing write unknown and still bills an explicit zero', () => {
    const basis: ModelUsage['basis'] = {
      protocolId: 'openrouter/chat',
      profileId: 'openrouter.chat',
      profileVersion: 1,
    };
    expect(
      costMicrosFromUsage(
        model,
        observed(
          {
            inputTokens: 100,
            outputTokens: 10,
            cacheReadTokens: 0,
            cacheWriteTokens: null,
            completeness: 'partial',
          },
          { ...applicable, cacheWriteTokens: 'undetermined' },
          basis,
        ),
      ),
    ).toBeNull();
    expect(
      costMicrosFromUsage(
        model,
        observed(
          {
            inputTokens: 100,
            outputTokens: 10,
            cacheReadTokens: 0,
            cacheWriteTokens: 0,
            completeness: 'complete',
          },
          applicable,
          basis,
        ),
      ),
    ).toBe(240);
  });

  it('does not promote a v1 null cache write to not_applicable', () => {
    expect(
      costMicrosFromUsage(model, {
        inputTokens: 100,
        outputTokens: 10,
        cacheReadTokens: 0,
        cacheWriteTokens: null,
        completeness: 'partial',
      }),
    ).toBeNull();
  });
});

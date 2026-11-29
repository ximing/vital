import type { ModelUsage } from '@soiljs/models';
import { llmCostIsPriced, resolveLlmCost, type LlmModelPricing } from '@vital/dto';

type CacheCounter = 'cacheReadTokens' | 'cacheWriteTokens';

/** Pre-0.5 snapshots omit schemaVersion. Null cache counters stay unknown. */
export type LegacyModelUsage = {
  schemaVersion?: undefined;
  inputTokens: number | null;
  outputTokens: number | null;
  cacheReadTokens: number | null;
  cacheWriteTokens: number | null;
  completeness?: ModelUsage['completeness'];
};

export type BillableUsage = ModelUsage | LegacyModelUsage;

type CacheCharge = { kind: 'skip' } | { kind: 'unknown' } | { kind: 'tokens'; tokens: number };
export interface PriceTier {
  inputTokensAbove: number;
  input: number;
  output: number;
  cacheRead: number;
  cacheWrite: number;
}
export interface PricedModel {
  id: string;
  cost: {
    input: number;
    output: number;
    cacheRead: number;
    cacheWrite: number;
    tiers?: PriceTier[];
  };
}
export function applyModelPricing<T extends PricedModel>(
  model: T,
  overlay: LlmModelPricing | undefined,
  timeZone: string,
  at = new Date(),
): T {
  const resolved = resolveLlmCost(model.cost, overlay, at, timeZone);
  return resolved.source === 'catalog' ? model : { ...model, cost: resolved.cost };
}
export function modelIsPriced(model: PricedModel): boolean {
  return llmCostIsPriced(model.cost);
}
/**
 * A schema 2 counter marked not_applicable and left null is omitted.
 * It does not make the charge unknown, and it is not coerced to 0.
 * applicable or undetermined nulls stay unknown when their rate differs from input.
 * Objects without schemaVersion 2 keep that v1 rule for every null cache counter.
 */
function cacheCharge(
  usage: BillableUsage,
  counter: CacheCounter,
  rate: number,
  inputRate: number,
): CacheCharge {
  const value = usage[counter];
  if (usage.schemaVersion !== 2) {
    if (value === null && rate !== inputRate) return { kind: 'unknown' };
    return { kind: 'tokens', tokens: value ?? 0 };
  }
  const applicability = usage.applicability[counter];
  if (applicability === 'not_applicable' && value === null) return { kind: 'skip' };
  if (
    (applicability === 'applicable' || applicability === 'undetermined') &&
    value === null &&
    rate !== inputRate
  )
    return { kind: 'unknown' };
  return { kind: 'tokens', tokens: value ?? 0 };
}

/** Input includes caches. Missing billing components are unknown, never free. */
export function costMicrosFromUsage(model: PricedModel, usage: BillableUsage): number | null {
  if (!modelIsPriced(model) || usage.inputTokens === null || usage.outputTokens === null)
    return null;
  let rates = model.cost;
  let threshold = -1;
  for (const tier of model.cost.tiers ?? []) {
    if (usage.inputTokens > tier.inputTokensAbove && tier.inputTokensAbove > threshold) {
      rates = tier;
      threshold = tier.inputTokensAbove;
    }
  }
  const { input, output, cacheRead, cacheWrite } = rates;
  const read = cacheCharge(usage, 'cacheReadTokens', cacheRead, input);
  const write = cacheCharge(usage, 'cacheWriteTokens', cacheWrite, input);
  if (read.kind === 'unknown' || write.kind === 'unknown') return null;
  const readTokens = read.kind === 'tokens' ? read.tokens : 0;
  const writeTokens = write.kind === 'tokens' ? write.tokens : 0;
  if (readTokens + writeTokens > usage.inputTokens) return null;
  return Math.round(
    (usage.inputTokens - readTokens - writeTokens) * input +
      usage.outputTokens * output +
      readTokens * cacheRead +
      writeTokens * cacheWrite,
  );
}

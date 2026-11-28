import type { ModelUsage } from '@soiljs/models';
import { llmCostIsPriced, resolveLlmCost, type LlmModelPricing } from '@vital/dto';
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
/** Input includes caches. Missing billing components are unknown, never free. */
export function costMicrosFromUsage(model: PricedModel, usage: ModelUsage): number | null {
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
  if (
    (cacheRead !== input && usage.cacheReadTokens === null) ||
    (cacheWrite !== input && usage.cacheWriteTokens === null)
  )
    return null;
  const read = usage.cacheReadTokens ?? 0;
  const write = usage.cacheWriteTokens ?? 0;
  if (read + write > usage.inputTokens) return null;
  return Math.round(
    (usage.inputTokens - read - write) * input +
      usage.outputTokens * output +
      read * cacheRead +
      write * cacheWrite,
  );
}

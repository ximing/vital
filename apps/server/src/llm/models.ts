import type {
  BoundModel,
  DialogueMessage,
  ModelUsage,
  ProtocolObject,
  ProtocolRequest,
} from '@soiljs/models';
import { openaiChat } from '@soiljs/models/openai';
import { openaiCompatibleChat } from '@soiljs/models/openai-compatible';
import { anthropicMessages } from '@soiljs/models/anthropic';
import { geminiGenerateContent } from '@soiljs/models/gemini';
import { deepseekChat } from '@soiljs/models/deepseek';
import { kimiChat } from '@soiljs/models/kimi';
import { glmChat } from '@soiljs/models/glm';
import { openrouterChat } from '@soiljs/models/openrouter';
import type { LlmCapability, LlmCatalogProvider, LlmRouteTarget } from '@vital/dto';
import { AppError } from '../errors.js';
import type { LlmStore, StoredLlmProvider, User } from '../db/schema.js';
import { loadLlmStore } from './store.js';
import { completeModel, modelFetch } from './model-transport.js';
import { executionContext, skipExecution, withExecution } from '../agent/executions.service.js';
import { decryptSecret } from './crypto.js';
import { CATALOG_TIERS } from './catalog-tiers.js';
import { BUILTIN_CATALOG } from './catalog.js';
import { applyModelPricing, costMicrosFromUsage, type PricedModel } from './pricing.js';
import { isJobControl } from './host-control.js';

export const BUILTIN_PROVIDER_IDS = BUILTIN_CATALOG.map((p) => p.id);
export function llmCatalog(): LlmCatalogProvider[] {
  return structuredClone(BUILTIN_CATALOG);
}
export interface ResolvedModel {
  model: PricedModel;
  bound: BoundModel;
  apiKey: string;
  route: LlmRouteTarget;
  stored: StoredLlmProvider;
}
export type ModelResolveOverride = (
  stored: StoredLlmProvider,
  route: LlmRouteTarget,
  apiKey: string,
  json?: boolean,
) => ResolvedModel | null;
let resolveOverride: ModelResolveOverride | null = null;
export function setModelResolveOverride(next: ModelResolveOverride | null): void {
  resolveOverride = next;
}

const URLS: Record<string, string> = {
  openai: 'https://api.openai.com/v1',
  anthropic: 'https://api.anthropic.com',
  google: 'https://generativelanguage.googleapis.com',
  deepseek: 'https://api.deepseek.com',
  moonshot: 'https://api.moonshot.cn/v1',
  openrouter: 'https://openrouter.ai/api/v1',
  groq: 'https://api.groq.com/openai/v1',
  mistral: 'https://api.mistral.ai/v1',
  xai: 'https://api.x.ai/v1',
  zhipu: 'https://open.bigmodel.cn/api/paas/v4',
};
/** The adapters validate all typed/native fields before any network dispatch. */
export function bindProvider(
  stored: StoredLlmProvider,
  route: LlmRouteTarget,
  apiKey: string,
  json = false,
): BoundModel {
  const params = { ...route.parameters };
  const catalog = BUILTIN_CATALOG.find(
    (provider) => provider.id === stored.providerId,
  )?.models.find((model) => model.id === route.model);
  const levels = catalog?.thinkingLevels ?? [];
  if (
    params.reasoning_effort === undefined &&
    params.thinking === undefined &&
    catalog?.reasoning &&
    !levels.includes('off') &&
    levels[0] !== undefined
  ) {
    params.reasoning_effort = levels[0];
  }
  if (
    stored.providerId === 'zhipu' &&
    params.reasoning_effort !== undefined &&
    params.thinking === undefined
  ) {
    params.thinking = { type: 'enabled' };
  }
  const aliases: Record<string, string> = {
    temperature: 'temperature',
    top_p: 'topP',
    max_tokens: 'maxOutputTokens',
    max_completion_tokens: 'maxOutputTokens',
    response_format: 'responseFormat',
    reasoning_effort: 'reasoningEffort',
    thinking: 'thinking',
    tool_choice: 'toolChoice',
    include_stream_usage: 'includeStreamUsage',
    max_tokens_param: 'maxTokensParam',
    clear_thinking: 'clearThinking',
    do_sample: 'doSample',
    verbosity: 'verbosity',
    store: 'store',
  };
  if (params.max_tokens !== undefined && params.max_completion_tokens !== undefined)
    throw AppError.of(400, 'VALIDATION_ERROR');
  const extra: Record<string, unknown> = {};
  const fields: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(params)) {
    const alias = aliases[key];
    if (alias) fields[alias] = value;
    else extra[key] = value;
  }
  const id = stored.providerId;
  let protocol: ProtocolObject<ProtocolRequest> = openaiCompatibleChat;
  const nativeExtra = Object.keys(extra).length > 0;
  if (
    id === 'openai' &&
    params.temperature === undefined &&
    params.top_p === undefined &&
    params.max_tokens === undefined &&
    !nativeExtra
  )
    protocol = openaiChat;
  else if (id === 'anthropic') protocol = anthropicMessages;
  else if (id === 'google') protocol = geminiGenerateContent;
  else if (id === 'deepseek' && !nativeExtra) protocol = deepseekChat;
  else if (
    id === 'moonshot' &&
    params.temperature === undefined &&
    params.top_p === undefined &&
    !nativeExtra &&
    !json &&
    fields.responseFormat === undefined
  )
    protocol = kimiChat;
  else if (id === 'openrouter') protocol = openrouterChat;
  else if (id === 'zhipu') protocol = glmChat;
  if (json) fields.responseFormat = { type: 'json_object' };
  if (id === 'anthropic') {
    fields.maxOutputTokens ??= 8192;
    if (fields.reasoningEffort !== undefined) {
      fields.effort = fields.reasoningEffort;
      delete fields.reasoningEffort;
    }
  }
  if (id === 'google') {
    if (fields.reasoningEffort !== undefined) {
      fields.thinkingLevel = fields.reasoningEffort;
      delete fields.reasoningEffort;
    }
    if (fields.responseFormat !== undefined) {
      const format = fields.responseFormat as { type?: string };
      if (format.type !== 'json_object' && format.type !== 'text')
        throw AppError.of(400, 'VALIDATION_ERROR');
      fields.responseMimeType = format.type === 'json_object' ? 'application/json' : 'text/plain';
      delete fields.responseFormat;
    }
  }
  if (id === 'openrouter' && (Object.keys(params).length || json)) fields.requireParameters = true;
  if (protocol === openaiCompatibleChat) {
    if (params.max_completion_tokens !== undefined) fields.maxTokensParam = 'max_completion_tokens';
    if (nativeExtra) fields.extraBody = extra;
  } else if (nativeExtra) throw AppError.of(400, 'VALIDATION_ERROR');
  const bound = protocol.bind({
    model: route.model,
    baseUrl: stored.baseUrl ?? URLS[id] ?? '',
    apiKey,
    fetch: modelFetch,
    ...fields,
  });
  // Eager validation, including extraBody reserved/auth fields; no request is sent.
  bound.encode({ messages: [{ role: 'user', content: 'validate' }] });
  return bound;
}

function resolve(stored: StoredLlmProvider, route: LlmRouteTarget): ResolvedModel | null {
  const apiKey = decryptSecret(stored.apiKeyEnc);
  if (!apiKey || !stored.models.includes(route.model)) return null;
  if (resolveOverride) return resolveOverride(stored, route, apiKey);
  const catalog = BUILTIN_CATALOG.find((p) => p.id === stored.providerId)?.models.find(
    (m) => m.id === route.model,
  );
  const tiers = CATALOG_TIERS[`${stored.providerId}:${route.model}`];
  return {
    stored,
    route,
    apiKey,
    bound: bindProvider(stored, route, apiKey),
    model: {
      id: route.model,
      cost: {
        ...(catalog?.cost ?? { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 }),
        ...(tiers ? { tiers } : {}),
      },
    },
  };
}
export function resolveModelFor(store: LlmStore, capability: LlmCapability): ResolvedModel | null {
  const selected = store.routing[capability] ?? store.routing.default;
  if (!selected) return null;
  const stored = store.providers.find((p) => p.id === selected.providerId);
  if (!stored) return null;
  return resolve(stored, {
    ...selected,
    parameters: { ...stored.modelParameters?.[selected.model], ...selected.parameters },
  });
}
export interface LlmRunUsage {
  promptTokens: number | null;
  completionTokens: number | null;
  costMicros: number | null;
}
export interface LlmRunResult {
  text: string;
  usage: LlmRunUsage;
  model: string;
}
export function runUsage(
  resolved: ResolvedModel,
  usage: ModelUsage,
  timezone: string,
): LlmRunUsage {
  return {
    promptTokens: usage.inputTokens,
    completionTokens: usage.outputTokens,
    costMicros: costMicrosFromUsage(
      applyModelPricing(
        resolved.model,
        resolved.stored.modelPricing?.[resolved.model.id],
        timezone,
      ),
      usage,
    ),
  };
}
export function mapLlmError(error: unknown): never {
  if (error instanceof AppError || isJobControl(error)) throw error;
  if (error instanceof Error && ['TimeoutError', 'AbortError'].includes(error.name))
    throw AppError.of(504, 'LLM_TIMEOUT');
  throw AppError.of(502, 'LLM_UNAVAILABLE');
}
async function completion(
  resolved: ResolvedModel,
  userId: string,
  capability: string,
  timezone: string,
  messages: DialogueMessage[],
  timeoutMs = 60_000,
  json = false,
  accountName?: string,
): Promise<LlmRunResult> {
  try {
    const bound = json
      ? (resolveOverride?.(resolved.stored, resolved.route, resolved.apiKey, true)?.bound ??
        bindProvider(resolved.stored, resolved.route, resolved.apiKey, true))
      : resolved.bound;
    const result = await completeModel(
      {
        userId,
        capability,
        resolved: { ...resolved, bound },
        timezone,
        ...(accountName ? { accountName } : {}),
      },
      { messages, signal: AbortSignal.timeout(timeoutMs) },
    );
    if (result.finishReason === 'length') throw AppError.of(502, 'LLM_OUTPUT_TRUNCATED');
    if (!result.text.trim() || result.finishReason === 'content_filter')
      throw AppError.of(502, 'LLM_UNAVAILABLE');
    return {
      text: result.text.trim(),
      model: resolved.model.id,
      usage: runUsage(resolved, result.usage, timezone),
    };
  } catch (error) {
    mapLlmError(error);
  }
}
export async function completeText(
  user: User,
  capability: LlmCapability,
  input: {
    systemPrompt?: string;
    messages: { role: 'user'; content: string }[];
    timeoutMs?: number;
    json?: boolean;
  },
): Promise<LlmRunResult | null> {
  if (!executionContext())
    return withExecution({ userId: user.id, capability }, () =>
      completeText(user, capability, input),
    );
  const resolved = resolveModelFor(await loadLlmStore(user.id), capability);
  if (!resolved) {
    skipExecution('NO_MODEL');
    return null;
  }
  const messages: DialogueMessage[] = [
    ...(input.systemPrompt ? [{ role: 'system' as const, content: input.systemPrompt }] : []),
    ...input.messages,
  ];
  return completion(
    resolved,
    user.id,
    capability,
    user.timezone,
    messages,
    input.timeoutMs,
    input.json,
    user.displayName,
  );
}
export async function testProviderModel(
  userId: string,
  stored: StoredLlmProvider,
  modelId: string,
  timezone = 'Asia/Shanghai',
  accountName?: string,
): Promise<{ ok: true }> {
  if (!executionContext())
    return withExecution({ userId, capability: 'llm.test' }, () =>
      testProviderModel(userId, stored, modelId, timezone, accountName),
    );
  if (!stored.models.includes(modelId)) throw AppError.of(400, 'VALIDATION_ERROR');
  const resolved = resolve(stored, {
    providerId: stored.id,
    model: modelId,
    parameters: stored.modelParameters?.[modelId],
  });
  if (!resolved) throw AppError.of(400, 'LLM_NOT_CONFIGURED');
  await completion(
    resolved,
    userId,
    'llm.test',
    timezone,
    [{ role: 'user', content: 'Reply with only: pong' }],
    undefined,
    false,
    accountName,
  );
  return { ok: true };
}

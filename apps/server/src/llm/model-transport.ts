import { randomUUID } from 'node:crypto';
import { AsyncLocalStorage } from 'node:async_hooks';
import type { BoundModel, BoundCallInput, ModelResult } from '@soiljs/models';
import { config } from '../config.js';
import { pinnedFetch } from '../extract/pin.js';
import { applyModelPricing, modelIsPriced } from './pricing.js';
import { beginModelCall } from './telemetry.js';
import type { ResolvedModel } from './models.js';
import { hostControl } from './host-control.js';
import { normalizeModelError } from './model-errors.js';
import { ModelTrace, scrub, jsonValue } from './observability.js';

export const modelFetch: typeof globalThis.fetch = (input, init) =>
  pinnedFetch(input, init, { production: config.NODE_ENV === 'production' });
export function withPinnedModelFetch<T extends object>(options: T): T & { fetch: typeof fetch } {
  return { ...options, fetch: modelFetch };
}
const activeCalls = new Set<Promise<void>>();
function trackCall() {
  let resolve!: () => void;
  const promise = new Promise<void>((done) => {
    resolve = done;
  });
  activeCalls.add(promise);
  return {
    promise,
    settle() {
      activeCalls.delete(promise);
      resolve();
    },
  };
}
export async function drainModelCalls(): Promise<void> {
  await Promise.allSettled([...activeCalls]);
}
export interface ModelCall {
  userId: string;
  capability: string;
  resolved: ResolvedModel;
  timezone: string;
  trace?: ModelTrace;
  onResult?: (result: ModelResult) => void;
  pending?: Promise<void>[];
}
async function begin(input: ModelCall) {
  const { resolved } = input;
  const model = applyModelPricing(
    resolved.model,
    resolved.stored.modelPricing?.[resolved.model.id],
    input.timezone,
  );
  return beginModelCall({
    userId: input.userId,
    capability: input.capability,
    model: model.id,
    provider: resolved.stored.id,
    priced: modelIsPriced(model),
    pricedModel: model,
  });
}
/** One wrapper owns admission, finalization and the canonical physical generation span. */
export function trackedModel(input: ModelCall, control = true): BoundModel {
  const bound = input.resolved.bound;
  const resume = AsyncLocalStorage.snapshot();
  async function admission() {
    try {
      return await resume(() => begin(input));
    } catch (error) {
      throw control ? hostControl(error) : error;
    }
  }
  function callTrace(request: BoundCallInput) {
    const trace =
      input.trace ?? new ModelTrace(input.capability, input.userId, [input.resolved.apiKey]);
    const startedAt = new Date().toISOString();
    const callId = randomUUID();
    return (result?: ModelResult, error?: unknown) => {
      if (result) input.onResult?.(result);
      trace.add({
        kind: 'generation',
        spanId: callId,
        name: input.capability,
        startedAt,
        endedAt: new Date().toISOString(),
        status: error ? 'failed' : 'completed',
        attributes: {
          callId,
          providerId: input.resolved.stored.providerId,
          modelId: bound.model,
          nativeParameters: { ...input.resolved.route.parameters },
          inputMessages: jsonValue(request.messages),
          ...(result
            ? {
                outputMessage: { role: 'assistant', content: result.text },
                reasoningContent: result.reasoningText,
                toolCalls: result.toolCalls.map((call) => jsonValue(call)),
                usage: { ...result.usage },
                physicalAttempts: [{ physicalAttemptIndex: 1, usage: { ...result.usage } }],
                finishReason: result.finishReason,
              }
            : {}),
          requestStage: result ? 'response-received' : 'dispatched',
        },
      });
      if (!input.trace) trace.finish(error ? 'failed' : 'completed');
    };
  }
  return {
    protocolId: bound.protocolId,
    model: bound.model,
    baseUrl: bound.baseUrl,
    meta: bound.meta,
    encode: (request) => bound.encode(request),
    replay: (continuation) => bound.replay(continuation),
    async generate(request) {
      const tracked = trackCall();
      try {
        const finish = await admission();
        const report = callTrace(request);
        try {
          const result = await bound.generate(request);
          await finish(result);
          report(result);
          return result;
        } catch (error) {
          const failure = normalizeModelError(error);
          await finish(undefined, failure);
          report(undefined, failure);
          throw control ? hostControl(failure, 'dispatched') : failure;
        }
      } finally {
        tracked.settle();
      }
    },
    async *stream(request) {
      const tracked = trackCall();
      input.pending?.push(tracked.promise);
      try {
        const finish = await admission();
        const report = callTrace(request);
        let result: ModelResult | undefined;
        let failure: unknown;
        try {
          for await (const event of bound.stream(request)) {
            if (event.type === 'response.completed') result = event.response;
            yield scrub(event, [input.resolved.apiKey]);
          }
        } catch (error) {
          failure = normalizeModelError(error);
          throw control ? hostControl(failure, 'dispatched') : failure;
        } finally {
          await finish(result, failure);
          report(result, failure ?? (result ? undefined : new Error('Stream interrupted')));
        }
      } finally {
        tracked.settle();
      }
    },
  };
}
export async function completeModel(
  input: ModelCall,
  request: BoundCallInput,
): Promise<ModelResult> {
  return trackedModel(input, false).generate(request);
}

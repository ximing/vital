import { randomUUID } from 'node:crypto';
import { AsyncLocalStorage } from 'node:async_hooks';
import { projectModelAttempt } from '@soiljs/cloud';
import type { BoundModel, BoundCallInput, JsonValue, ModelResult } from '@soiljs/models';
import { config } from '../config.js';
import { pinnedFetch } from '../extract/pin.js';
import { applyModelPricing, modelIsPriced } from './pricing.js';
import { beginModelCall } from './telemetry.js';
import type { ResolvedModel } from './models.js';
import { hostControl } from './host-control.js';
import { normalizeModelError } from './model-errors.js';
import {
  ModelTrace,
  currentModelTrace,
  scrub,
  jsonValue,
  serializeTraceError,
  isDailyModelBudget,
} from './observability.js';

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
  /** Account display name, reported as a trace tag. */
  accountName?: string;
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
function stagedError(error: unknown, secrets: readonly string[], requestStage: string): JsonValue {
  const serialized = serializeTraceError(error, secrets);
  if (!serialized || typeof serialized !== 'object' || Array.isArray(serialized)) return serialized;
  if (typeof serialized.requestStage === 'string') return serialized;
  return { ...serialized, requestStage };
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
    // A turn already has the tree. A standalone call becomes its own agent → generation tree.
    const inherited = input.trace ?? currentModelTrace();
    const trace =
      inherited ??
      new ModelTrace(
        input.capability,
        input.userId,
        [input.resolved.apiKey],
        true,
        input.accountName,
      );
    const startedAt = new Date().toISOString();
    const callId = randomUUID();
    return (
      result: ModelResult | undefined,
      error: unknown,
      stage: {
        deliveryState: 'not-sent' | 'may-have-been-sent' | 'response-received';
        requestStage: 'admission_rejected' | 'dispatched' | 'response-received';
      },
    ) => {
      if (result) input.onResult?.(result);
      const serialized = error === undefined ? undefined : stagedError(error, trace.secrets, stage.requestStage);
      const projected = projectModelAttempt({
        callId,
        physicalAttemptIndex: 1,
        spanId: callId,
        name: input.capability,
        startedAt,
        endedAt: new Date().toISOString(),
        status: error === undefined ? 'completed' : 'failed',
        model: { model: bound.model, protocolId: bound.protocolId },
        providerId: input.resolved.stored.providerId,
        namespace: 'vital',
        ...stage,
        ...(result ? { result } : {}),
      });
      trace.add({
        ...projected,
        kind: 'generation',
        ...(serialized !== undefined ? { error: serialized } : {}),
        attributes: {
          ...projected.attributes,
          nativeParameters: { ...input.resolved.route.parameters },
          inputMessages: jsonValue(request.messages),
          ...(result
            ? {
                outputMessage: { role: 'assistant', content: result.text },
                reasoningContent: result.reasoningText,
                toolCalls: result.toolCalls.map((call) => jsonValue(call)),
              }
            : {}),
        },
      });
      if (!inherited)
        trace.finish(error === undefined ? 'completed' : isDailyModelBudget(error) ? 'budget_exhausted' : 'failed', {
          ...(error !== undefined ? { error: serialized ?? error } : {}),
          input: request.messages,
          ...(result ? { output: result.text } : {}),
        });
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
      const report = callTrace(request);
      try {
        let finish: Awaited<ReturnType<typeof admission>>;
        try {
          finish = await admission();
        } catch (error) {
          report(undefined, error, { deliveryState: 'not-sent', requestStage: 'admission_rejected' });
          throw error;
        }
        try {
          const result = await bound.generate(request);
          await finish(result);
          report(result, undefined, {
            deliveryState: 'response-received',
            requestStage: 'response-received',
          });
          return result;
        } catch (error) {
          const failure = normalizeModelError(error);
          await finish(undefined, failure);
          report(undefined, failure, { deliveryState: 'may-have-been-sent', requestStage: 'dispatched' });
          throw control ? hostControl(failure, 'dispatched') : failure;
        }
      } finally {
        tracked.settle();
      }
    },
    async *stream(request) {
      const tracked = trackCall();
      input.pending?.push(tracked.promise);
      const report = callTrace(request);
      try {
        let finish: Awaited<ReturnType<typeof admission>>;
        try {
          finish = await admission();
        } catch (error) {
          report(undefined, error, { deliveryState: 'not-sent', requestStage: 'admission_rejected' });
          throw error;
        }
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
          if (failure !== undefined)
            report(result, failure, { deliveryState: 'may-have-been-sent', requestStage: 'dispatched' });
          else if (result)
            report(result, undefined, {
              deliveryState: 'response-received',
              requestStage: 'response-received',
            });
          else
            report(undefined, new Error('Stream interrupted'), {
              deliveryState: 'may-have-been-sent',
              requestStage: 'dispatched',
            });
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

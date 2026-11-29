import { randomUUID } from 'node:crypto';
import type {
  BoundModel,
  BoundCallInput,
  ModelResult,
  ModelToolCall,
  ModelUsage,
  JsonValue,
} from '@soiljs/models';
import { openaiCompatibleChat } from '@soiljs/models/openai-compatible';
import { AppError } from '../../src/errors.js';

export type ModelContext = BoundCallInput;
export function toolCall(name: string, input: JsonValue): ModelToolCall {
  return { id: randomUUID(), name, input };
}
const fauxUsageBasis: ModelUsage['basis'] = {
  protocolId: 'openai-compatible/v1/chat',
  profileId: 'openai-compatible.chat',
  profileVersion: 1,
};
const applicableCounters: ModelUsage['applicability'] = {
  inputTokens: 'applicable',
  outputTokens: 'applicable',
  cacheReadTokens: 'applicable',
  cacheWriteTokens: 'applicable',
};
/** Schema 2 usage for scripted results. Callers pass applicability; this does not infer it. */
export function modelUsage(
  counters: Pick<
    ModelUsage,
    'inputTokens' | 'outputTokens' | 'cacheReadTokens' | 'cacheWriteTokens' | 'completeness'
  >,
  options?: {
    applicability?: ModelUsage['applicability'];
    basis?: ModelUsage['basis'];
  },
): ModelUsage {
  return {
    schemaVersion: 2,
    observed: true,
    ...counters,
    applicability: options?.applicability ?? applicableCounters,
    basis: options?.basis ?? fauxUsageBasis,
  };
}
export function modelResult(
  content: string | ModelToolCall | ModelToolCall[],
  options: Partial<ModelResult> = {},
): ModelResult {
  const calls = typeof content === 'string' ? [] : Array.isArray(content) ? content : [content];
  const decoded = openaiCompatibleChat.decode(
    {
      choices: [
        {
          finish_reason: calls.length ? 'tool_calls' : 'stop',
          message: {
            role: 'assistant',
            content: typeof content === 'string' ? content : '',
            tool_calls: calls.map((call) => ({
              id: call.id,
              type: 'function',
              function: { name: call.name, arguments: JSON.stringify(call.input) },
            })),
          },
        },
      ],
      usage: {
        prompt_tokens: 10,
        completion_tokens: 5,
        prompt_tokens_details: { cached_tokens: 0 },
      },
    },
    'faux-1',
  );
  return {
    ...decoded,
    usage: modelUsage({
      inputTokens: 10,
      outputTokens: 5,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
      completeness: 'complete',
    }),
    ...options,
  };
}
type Script =
  ModelResult | Error | ((request: BoundCallInput) => ModelResult | Promise<ModelResult>);
/** Offline native BoundModel. Every generated/streamed result is a Soil contract. */
export function scriptedModel(model = 'faux-1') {
  let responses: Script[] = [];
  const state = { callCount: 0 };
  const base = openaiCompatibleChat.bind({
    model,
    baseUrl: 'https://offline.invalid/v1',
    apiKey: 'offline',
  });
  const calls: BoundCallInput[] = [];
  async function generate(input: BoundCallInput): Promise<ModelResult> {
    input.signal?.throwIfAborted();
    state.callCount++;
    calls.push(input);
    const response = responses.shift();
    if (!response) throw new Error('Offline model script exhausted');
    if (response instanceof Error) throw response;
    const result = typeof response === 'function' ? await response(input) : response;
    return {
      ...result,
      model,
      ...(result.continuation ? { continuation: { ...result.continuation, model } } : {}),
    };
  }
  const bound: BoundModel = {
    ...base,
    generate,
    async *stream(input) {
      const response = await generate(input);
      if (response.text) yield { type: 'text.delta', delta: response.text };
      for (const call of response.toolCalls) yield { type: 'tool_call.done', toolCall: call };
      yield { type: 'response.completed', response };
    },
  };
  return {
    bound,
    state,
    calls,
    setResponses(next: Script[]) {
      responses = [...next];
    },
    getPendingResponseCount: () => responses.length,
  };
}
export function modelFailure(reason: 'error' | 'aborted', message = 'Offline model failed'): Error {
  return reason === 'aborted'
    ? new DOMException(message, 'AbortError')
    : new AppError(502, 'LLM_UNAVAILABLE', message);
}

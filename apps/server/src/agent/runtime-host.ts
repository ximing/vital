import { AsyncLocalStorage } from 'node:async_hooks';
import { randomUUID } from 'node:crypto';
import {
  defineAgent,
  openRuntime,
  memoryStorage,
  type ToolDefinition,
  type TurnOutcome,
  type Runtime,
} from '@soiljs/agent';
import type { BoundModel, JsonValue } from '@soiljs/models';
import { AppError } from '../errors.js';
import {
  initializeObservability,
  flushObservability,
  runWithModelTrace,
  withTraceParent,
  type ModelTrace,
  scrub,
  jsonValue,
  serializeTraceError,
  isDailyModelBudget,
} from '../llm/observability.js';
import { drainModelCalls } from '../llm/model-transport.js';
import { hostControl, restoreControl } from '../llm/host-control.js';

interface Binding {
  model: BoundModel;
  instructions: string;
  tools: ReadonlyMap<string, ToolDefinition>;
  trace: ModelTrace;
  onTool?: (name: string, output: unknown) => Promise<void>;
  resume: ReturnType<typeof AsyncLocalStorage.snapshot>;
}
const bindings = new Map<string, Binding>();
let runtimePromise: Promise<Runtime> | undefined;
let stopping = false;
const active = new Set<Promise<unknown>>();
export async function initializeRuntime(runtimeName = 'vital-api'): Promise<Runtime> {
  const cloud = initializeObservability(runtimeName);
  runtimePromise ??= openRuntime({
    storage: memoryStorage(),
    services: { bindings },
    ...(cloud ? { cloud } : {}),
    authorizeCommand: (command) =>
      Promise.resolve({ allowed: command.actor.source !== 'cloud_console' }),
  });
  return runtimePromise;
}
function binding(context: Readonly<Record<string, unknown>>): Binding {
  const value = typeof context.bindingId === 'string' ? bindings.get(context.bindingId) : undefined;
  if (!value) throw new Error('Turn binding expired');
  return value;
}

/** Only metadata enters the singleton registry; callbacks live in the Turn binding. */
function runtimeTool(
  template: Pick<
    ToolDefinition,
    | 'name'
    | 'version'
    | 'description'
    | 'inputSchema'
    | 'modelInputSchema'
    | 'effect'
    | 'terminatesTurn'
  >,
): ToolDefinition {
  return {
    ...template,
    async execute(args, ctx) {
      const state = binding(ctx.context);
      const tool = state.tools.get(template.name);
      if (!tool) throw new Error('Unknown turn tool');
      const startedAt = new Date().toISOString();
      try {
        const output = await state.resume(() =>
          withTraceParent(ctx.stepId, () => tool.execute(args, ctx)),
        );
        await state.onTool?.(tool.name, output);
        state.trace.add({
          kind: 'tool',
          spanId: ctx.stepId,
          name: tool.name,
          startedAt,
          endedAt: new Date().toISOString(),
          status: 'completed',
          attributes: {
            toolName: tool.name,
            parsedArgs: jsonValue(args),
            businessData: jsonValue(output),
          },
        });
        return scrub(output, state.trace.secrets);
      } catch (error) {
        state.trace.add({
          kind: 'tool',
          spanId: ctx.stepId,
          name: tool.name,
          startedAt,
          endedAt: new Date().toISOString(),
          status: 'failed',
          error: serializeTraceError(error, state.trace.secrets),
          attributes: { toolName: tool.name },
        });
        throw hostControl(error, 'dispatched');
      }
    },
    async toModelResult(output, ctx): Promise<JsonValue> {
      const state = binding(ctx.context);
      const tool = state.tools.get(template.name);
      const presentation = tool?.toModelResult
        ? await tool.toModelResult(output, ctx)
        : jsonValue(output);
      const span = state.trace.spans.find((span) => span.spanId === ctx.stepId);
      if (span?.kind === 'tool')
        span.attributes = {
          ...span.attributes,
          modelPresentation: scrub(presentation, state.trace.secrets),
        };
      return presentation;
    },
  };
}

export interface HostTurnInput {
  name: string;
  model: BoundModel;
  instructions: string;
  prompt: string;
  tools: readonly ToolDefinition[];
  trace: ModelTrace;
  timeoutMs: number;
  pending?: Promise<void>[];
  requireToolTermination?: boolean;
  signal?: AbortSignal;
  maxToolCalls?: number;
  onToken?: (text: string) => void;
  onTool?: (name: string, output: unknown) => Promise<void>;
}
export async function runHostTurn(input: HostTurnInput): Promise<TurnOutcome> {
  if (stopping) throw AppError.of(503, 'LLM_UNAVAILABLE');
  const task = runWithModelTrace(input.trace, () => execute(input));
  active.add(task);
  try {
    return await task;
  } finally {
    active.delete(task);
  }
}
async function execute(input: HostTurnInput): Promise<TurnOutcome> {
  input.trace.annotate({ input: input.prompt });
  const runtime = await initializeRuntime();
  const bindingId = randomUUID();
  const resume = AsyncLocalStorage.snapshot();
  bindings.set(bindingId, {
    model: input.model,
    resume,
    instructions: scrub(input.instructions, input.trace.secrets),
    tools: new Map(input.tools.map((tool) => [tool.name, tool])),
    trace: input.trace,
    ...(input.onTool ? { onTool: input.onTool } : {}),
  });
  // Definitions contain only stable schemas and resolvers. No request closures or keys.
  const agent = defineAgent({
    id: input.name,
    version: '1',
    toolExecution: 'sequential',
    onMaxTokens: 'fail',
    limits: { maxToolCalls: input.maxToolCalls ?? 12, maxModelCalls: 16 },
    resolveModel: (ctx) => binding(ctx.turnContext).model,
    resolveInstructions: (ctx) => binding(ctx.turnContext).instructions,
    tools: input.tools.map((template) =>
      runtimeTool({
        name: template.name,
        version: template.version,
        description: template.description,
        inputSchema: template.inputSchema,
        ...(template.modelInputSchema ? { modelInputSchema: template.modelInputSchema } : {}),
        effect: template.effect,
        ...(template.terminatesTurn !== undefined
          ? { terminatesTurn: template.terminatesTurn }
          : {}),
      }),
    ),
  });
  let unsubscribe: (() => void) | undefined;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let cancel: (() => void) | undefined;
  let failure: unknown;
  try {
    const session = await runtime.openSession(agent);
    input.trace.annotate({ hostSessionId: session.id });
    unsubscribe = runtime.subscribeRealtime((event) => {
      if (event.sessionId === session.id && event.type === 'text.delta')
        input.onToken?.(event.delta ?? '');
    });
    const turn = await resume(() =>
      session.send(scrub(input.prompt, input.trace.secrets), {
        context: { bindingId },
        limits: { maxToolCalls: input.maxToolCalls ?? 12 },
      }),
    );
    input.trace.annotate({ hostRunId: turn.id });
    cancel = () => {
      void turn.cancel().catch(() => {});
    };
    timer = setTimeout(cancel, input.timeoutMs);
    input.signal?.addEventListener('abort', cancel, { once: true });
    if (input.signal?.aborted) cancel();
    const result = await turn.wait();
    await Promise.all(input.pending ?? []);
    if (
      input.requireToolTermination &&
      result.status === 'completed' &&
      result.stopReason !== 'tool_terminated'
    ) {
      throw new AppError(502, 'LLM_INVALID_PROPOSAL', 'agent did not submit a proposal');
    }
    input.trace.finish(
      isDailyModelBudget(result.error)
        ? 'budget_exhausted'
        : result.status === 'completed'
          ? 'completed'
          : result.status === 'cancelled'
            ? 'cancelled'
            : 'failed',
      {
        ...(result.stopReason ? { stopReason: result.stopReason } : {}),
        ...(result.error !== undefined ? { error: result.error } : {}),
        ...(result.output !== undefined ? { output: result.output } : {}),
      },
    );
    const control = restoreControl(result.error);
    if (control) throw control;
    if (result.stopReason === 'max_tokens') throw AppError.of(502, 'LLM_OUTPUT_TRUNCATED');
    if (result.status === 'failed' && result.stopReason !== 'max_tool_calls')
      throw AppError.of(502, 'LLM_UNAVAILABLE');
    return result;
  } catch (error) {
    failure = error;
    throw error;
  } finally {
    input.trace.finish(
      isDailyModelBudget(failure) ? 'budget_exhausted' : 'failed',
      failure === undefined ? undefined : { error: failure },
    );
    if (timer) clearTimeout(timer);
    if (cancel) input.signal?.removeEventListener('abort', cancel);
    unsubscribe?.();
    bindings.delete(bindingId);
  }
}
export async function closeRuntime(): Promise<void> {
  stopping = true;
  await Promise.allSettled([...active]);
  await drainModelCalls();
  await flushObservability();
  if (runtimePromise) await (await runtimePromise).close();
}

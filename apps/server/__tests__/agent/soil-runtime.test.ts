import { afterAll, describe, expect, it } from 'vitest';
import type { BoundModel } from '@soiljs/models';
import { openaiCompatibleChat } from '@soiljs/models/openai-compatible';
import type { ToolDefinition } from '@soiljs/agent';
import { runHostTurn, closeRuntime } from '../../src/agent/runtime-host.js';
import { submitHeadlineTool } from '../../src/agent/tools.js';
import { ModelTrace } from '../../src/llm/observability.js';
import { hostControl } from '../../src/llm/host-control.js';
import { DeferredAgentJobError, LostAgentJobLeaseError } from '../../src/agent/job-runtime.js';
import { toAgentTool, type ChatTool } from '../../src/agent/chat/registry.js';
import { Type } from '@sinclair/typebox';
import { z } from 'zod';
import type { ToolCtx } from '../../src/agent/chat/types.js';
import { modelResult, scriptedModel, toolCall } from '../helpers/models.js';

afterAll(closeRuntime);
function run(
  model: BoundModel,
  tools: ToolDefinition[],
  extra: Partial<Parameters<typeof runHostTurn>[0]> = {},
) {
  return runHostTurn({
    name: `test-${tools.map((t) => t.name).join('-')}`,
    model,
    tools,
    instructions: 'test',
    prompt: 'test',
    timeoutMs: 1000,
    trace: new ModelTrace('test', 'user', [], true),
    ...extra,
  });
}
describe('singleton Soil runtime', () => {
  it('keeps concurrent wire credentials, models and system prompts isolated', async () => {
    const seen: number[] = [];
    const outcomes = await Promise.all(
      [0, 1].map((index) => {
        const model = openaiCompatibleChat.bind({
          model: `model-${index}`,
          apiKey: `key-${index}`,
          baseUrl: 'https://offline.invalid/v1',
          fetch: (_url, init) => {
            expect(new Headers(init?.headers).get('authorization')).toBe(`Bearer key-${index}`);
            if (typeof init?.body !== 'string') throw new Error('Expected JSON wire body');
            const body = JSON.parse(init.body) as { model: string; messages: unknown };
            expect(body.model).toBe(`model-${index}`);
            expect(JSON.stringify(body.messages)).toContain(`system-${index}`);
            expect(JSON.stringify(body.messages)).not.toContain(`system-${1 - index}`);
            seen.push(index);
            const chunk = {
              choices: [{ index: 0, delta: { content: `answer-${index}` }, finish_reason: 'stop' }],
            };
            return Promise.resolve(
              new Response(`data: ${JSON.stringify(chunk)}\n\ndata: [DONE]\n\n`, {
                headers: { 'content-type': 'text/event-stream' },
              }),
            );
          },
        });
        return run(model, [], { name: 'wire-isolation', instructions: `system-${index}` });
      }),
    );
    expect(seen.sort()).toEqual([0, 1]);
    expect(outcomes.map((outcome) => outcome.outputText)).toEqual(['answer-0', 'answer-1']);
  });
  it('terminates after exactly one validated proposal, with no summary request', async () => {
    const model = scriptedModel();
    model.setResponses([
      modelResult(toolCall('submit_headline', { headline: 'ready', suggestion: '' })),
    ]);
    let captured: unknown;
    const result = await run(model.bound, [
      submitHeadlineTool((args) => {
        captured = args;
      }) as ToolDefinition,
    ]);
    expect(result).toMatchObject({ status: 'completed', stopReason: 'tool_terminated' });
    expect(captured).toEqual({ headline: 'ready', suggestion: '' });
    expect(model.state.callCount).toBe(1);
  });
  it('invalid arguments never capture or terminate', async () => {
    const model = scriptedModel();
    model.setResponses([
      modelResult(toolCall('submit_headline', { headline: '' })),
      modelResult('cannot propose'),
    ]);
    let captured = false;
    const result = await run(model.bound, [
      submitHeadlineTool(() => {
        captured = true;
      }) as ToolDefinition,
    ]);
    expect(captured).toBe(false);
    expect(result.stopReason).toBe('end_turn');
    expect(model.state.callCount).toBe(2);
  });
  it('length never executes even a valid terminating tool', async () => {
    const model = scriptedModel();
    model.setResponses([
      modelResult(toolCall('submit_headline', { headline: 'partial', suggestion: '' }), {
        finishReason: 'length',
      }),
    ]);
    let captured = false;
    await expect(
      run(model.bound, [
        submitHeadlineTool(() => {
          captured = true;
        }) as ToolDefinition,
      ]),
    ).rejects.toMatchObject({ code: 'LLM_OUTPUT_TRUNCATED' });
    expect(captured).toBe(false);
  });
  it.each([
    new DeferredAgentJobError('DAILY_MODEL_BUDGET', new Date('2030-01-01')),
    new LostAgentJobLeaseError(),
  ])('reconstructs the exact host domain class: %s', async (error) => {
    const model = scriptedModel();
    model.bound.stream = () => ({
      [Symbol.asyncIterator]: () => ({ next: () => Promise.reject(hostControl(error) as Error) }),
    });
    await expect(run(model.bound, [], { name: 'host-control' })).rejects.toBeInstanceOf(
      error.constructor,
    );
    expect(model.state.callCount).toBe(0);
  });
  it('strictly caps a 15-call batch at 12 before execution', async () => {
    const model = scriptedModel();
    model.setResponses([
      modelResult(Array.from({ length: 15 }, () => toolCall('count', {}))),
      modelResult('done'),
    ]);
    let writes = 0;
    const result = await run(model.bound, [
      {
        name: 'count',
        version: '1',
        description: 'count',
        inputSchema: { type: 'object' },
        effect: 'none',
        execute: () => {
          writes++;
          return Promise.resolve({});
        },
      },
    ]);
    expect(writes).toBe(12);
    expect(result.stopReason).toBe('max_tool_calls');
  });
  it('isolates concurrent model, key and instructions on the same registered agent', async () => {
    const models = [scriptedModel('alice-model'), scriptedModel('bob-model')];
    const results = await Promise.all(
      models.map(async (model, index) => {
        model.setResponses([
          (request) => {
            expect(JSON.stringify(request.messages)).toContain(`prompt-${index}`);
            expect(JSON.stringify(request.messages)).not.toContain(`prompt-${1 - index}`);
            return modelResult(`answer-${index}`);
          },
        ]);
        return run(model.bound, [], {
          name: 'concurrent-users',
          instructions: `prompt-${index}`,
          prompt: `input-${index}`,
        });
      }),
    );
    expect(results.map((result) => result.outputText)).toEqual(['answer-0', 'answer-1']);
  });
  it('streams text and cancels disconnect without losing the partial text', async () => {
    const model = scriptedModel();
    model.bound.stream = async function* (request) {
      yield { type: 'text.delta', delta: 'partial' };
      await new Promise<void>((resolve) =>
        request.signal?.addEventListener(
          'abort',
          () => {
            resolve();
          },
          { once: true },
        ),
      );
      request.signal?.throwIfAborted();
    };
    const controller = new AbortController();
    let text = '';
    const result = await run(model.bound, [], {
      name: 'disconnect',
      signal: controller.signal,
      onToken(delta) {
        text += delta;
        controller.abort();
      },
    });
    expect(text).toBe('partial');
    expect(result.status).toBe('cancelled');
  });
  it('sequential same-turn mutation gate allows one write and model projection omits full details', async () => {
    const ctx: ToolCtx = {
      userId: 'alice',
      timezone: 'UTC',
      conversationId: 'c',
      page: { section: 'today', visibleTaskIds: [], visibleTruncated: false },
      gate: { mutated: false, plan: null },
      domainMutated: { value: false },
    };
    let writes = 0;
    const tool: ChatTool<unknown> = {
      name: 'test.mutate',
      label: 'mutate',
      description: 'mutate',
      parameters: Type.Object({}),
      input: z.object({}).strict(),
      mode: 'mutate',
      handler: () => {
        writes++;
        return Promise.resolve({
          status: 'ok',
          summary: 'saved',
          data: 'x'.repeat(9000),
          invalidate: ['tasks'],
        });
      },
    };
    const model = scriptedModel();
    model.setResponses([
      modelResult([toolCall(tool.name, {}), toolCall(tool.name, {})]),
      (request) => {
        const text = JSON.stringify(request.messages);
        expect(text).toContain('truncated');
        expect(text).not.toContain('x'.repeat(9000));
        return modelResult('saved');
      },
    ]);
    const outputs: unknown[] = [];
    await run(model.bound, [toAgentTool(tool, ctx)], {
      onTool: (_name, output) => {
        outputs.push(output);
        return Promise.resolve();
      },
    });
    expect(writes).toBe(1);
    expect(outputs[0]).toMatchObject({ data: 'x'.repeat(9000) });
    expect(outputs[1]).toMatchObject({ status: 'needs_input' });
  });
});

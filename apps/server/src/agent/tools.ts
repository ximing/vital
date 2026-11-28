import { Type, type Static } from '@sinclair/typebox';
import type { ToolDefinition } from '@soiljs/agent';
import type { TSchema } from '@sinclair/typebox';
import { Value } from '@sinclair/typebox/value';
export type ProposalTool<T extends TSchema = TSchema> = ToolDefinition<Static<T>>;
function validator<T extends TSchema>(schema: T) {
  return { '~standard': { version: 1 as const, vendor: 'typebox', validate(value: unknown) {
    return Value.Check(schema, value) ? { value } : { issues: [{ message: 'Invalid proposal arguments' }] };
  } } };
}
import { TODAY_MODULE_IDS } from '@vital/dto';
import { AGENT_MEMORY_SCOPES } from '../db/schema/agent.js';

/**
 * Agent capabilities are modeled as tool calls: the tool arguments ARE the
 * structured proposal. Each factory takes a capture callback — the harness
 * stops the loop once the proposal lands (see harness.ts).
 */

export const submitHeadlineSchema = Type.Object({
  /** One sentence: where this thread stands right now. */
  headline: Type.String({ minLength: 1, maxLength: 200 }),
  /** One concrete next move; empty string when nothing sensible. */
  suggestion: Type.String({ maxLength: 500 }),
  /**
   * Unlinked habit ids from the prompt that clearly belong to this thread.
   * Omit or leave empty when none qualify.
   */
  attachHabitIds: Type.Optional(Type.Array(Type.String({ minLength: 1, maxLength: 36 }), { maxItems: 8 })),
});
export type SubmitHeadlineArgs = Static<typeof submitHeadlineSchema>;

export function submitHeadlineTool(capture: (args: SubmitHeadlineArgs) => void): ProposalTool<typeof submitHeadlineSchema> {
  return {
    name: 'submit_headline',
    version: '1', effect: 'none', terminatesTurn: true,
    description:
      '提交该线程的一句话状态（headline）和一条下一步建议（suggestion）。若有未挂载习惯明确属于本线程，一并填 attachHabitIds。',
    inputSchema: validator(submitHeadlineSchema), modelInputSchema: submitHeadlineSchema,
    execute: (params) => {
      capture(params);
      return Promise.resolve({ accepted: true });
    },
  };
}

export const submitTodayLayoutSchema = Type.Object({
  modules: Type.Array(
    Type.Object({
      id: Type.String({ minLength: 1, maxLength: 20 }),
      text: Type.Optional(Type.String({ maxLength: 80 })),
    }),
    { minItems: 1, maxItems: TODAY_MODULE_IDS.length },
  ),
});
export type SubmitTodayLayoutArgs = Static<typeof submitTodayLayoutSchema>;

export function submitTodayLayoutTool(
  capture: (args: SubmitTodayLayoutArgs) => void,
): ProposalTool<typeof submitTodayLayoutSchema> {
  return {
    name: 'submit_today_layout',
    version: '1', effect: 'none', terminatesTurn: true,
    description:
      '提交今天页要展示的模块及顺序。note 的 text 只写材料推不出来的判断，不要复述任务和优先级。不要编造任务、天气或日程。',
    inputSchema: validator(submitTodayLayoutSchema), modelInputSchema: submitTodayLayoutSchema,
    execute: (params) => {
      capture(params);
      return Promise.resolve({ accepted: true });
    },
  };
}

export const submitNotificationSchema = Type.Object({ message: Type.String({ minLength: 1, maxLength: 200 }) });
export type SubmitNotificationArgs = Static<typeof submitNotificationSchema>;
export function submitNotificationTool(capture: (args: SubmitNotificationArgs) => void): ProposalTool<typeof submitNotificationSchema> {
  return { name: 'submit_notification', version: '1', effect: 'none', terminatesTurn: true,  description: '提交一句简短、自然、可行动的提醒文案。', inputSchema: validator(submitNotificationSchema), modelInputSchema: submitNotificationSchema, execute: (params) => { capture(params); return Promise.resolve({ accepted: true }); } };
}

export const proposeThreadsSchema = Type.Object({
  threads: Type.Array(
    Type.Object({
      /** Short thread name (≤ 20 chars ideal). Use the existing name when attaching. */
      name: Type.String({ minLength: 1, maxLength: 60 }),
      /** Open thread to attach these tasks to. Omit only when this is a new goal. */
      outcomeId: Type.Optional(Type.String()),
      /** Task ids from the provided list only. */
      taskIds: Type.Array(Type.String(), { minItems: 1 }),
      /** One-sentence headline for the new thread. */
      headline: Type.String({ maxLength: 200 }),
    }),
    { minItems: 1, maxItems: 5 },
  ),
});
export type ProposeThreadsArgs = Static<typeof proposeThreadsSchema>;

export function proposeThreadsTool(capture: (args: ProposeThreadsArgs) => void): ProposalTool<typeof proposeThreadsSchema> {
  return {
    name: 'propose_threads',
    version: '1', effect: 'none', terminatesTurn: true,
    description: '把未挂载的任务聚成 1-5 个线程。属于已有线程时带上 outcomeId，否则给出新名字、任务 id 和一句话状态。',
    inputSchema: validator(proposeThreadsSchema), modelInputSchema: proposeThreadsSchema,
    execute: (params) => {
      capture(params);
      return Promise.resolve({ accepted: true });
    },
  };
}

export const proposeSubtasksSchema = Type.Object({
  subtasks: Type.Array(
    Type.Object({
      title: Type.String({ minLength: 1, maxLength: 200 }),
      estimateMinutes: Type.Optional(Type.Integer({ minimum: 1, maximum: 24 * 60 })),
    }),
    { minItems: 1, maxItems: 10 },
  ),
});
export type ProposeSubtasksArgs = Static<typeof proposeSubtasksSchema>;

export function proposeSubtasksTool(capture: (args: ProposeSubtasksArgs) => void): ProposalTool<typeof proposeSubtasksSchema> {
  return {
    name: 'propose_subtasks',
    version: '1', effect: 'none', terminatesTurn: true,
    description: '把一个反复推迟的任务拆成 2-10 个可执行的子任务。',
    inputSchema: validator(proposeSubtasksSchema), modelInputSchema: proposeSubtasksSchema,
    execute: (params) => {
      capture(params);
      return Promise.resolve({ accepted: true });
    },
  };
}

export const submitDraftSchema = Type.Object({
  /** Execution-plan draft in Chinese, markdown bullet points. */
  draft: Type.String({ minLength: 1, maxLength: 2000 }),
  /** Optional split of the same plan into concrete subtasks. */
  subtasks: Type.Optional(
    Type.Array(
      Type.Object({
        title: Type.String({ minLength: 1, maxLength: 200 }),
        estimateMinutes: Type.Optional(Type.Integer({ minimum: 1, maximum: 24 * 60 })),
      }),
      { minItems: 1, maxItems: 8 },
    ),
  ),
});
export type SubmitDraftArgs = Static<typeof submitDraftSchema>;

export function submitDraftTool(capture: (args: SubmitDraftArgs) => void): ProposalTool<typeof submitDraftSchema> {
  return {
    name: 'submit_draft',
    version: '1', effect: 'none', terminatesTurn: true,
    description:
      '提交该任务的一份可执行方案草案（步骤顺序、所需材料和注意点），并在可拆时附带 2-8 个子任务。',
    inputSchema: validator(submitDraftSchema), modelInputSchema: submitDraftSchema,
    execute: (params) => {
      capture(params);
      return Promise.resolve({ accepted: true });
    },
  };
}

export const submitReportSchema = Type.Object({
  /** Daily-report notes in Chinese markdown, without the heading. */
  notes: Type.String({ minLength: 1, maxLength: 4000 }),
});
export type SubmitReportArgs = Static<typeof submitReportSchema>;

export function submitReportTool(capture: (args: SubmitReportArgs) => void): ProposalTool<typeof submitReportSchema> {
  return {
    name: 'submit_report',
    version: '1', effect: 'none', terminatesTurn: true,
    description: '提交日报「记录」一节的正文：客观、具体，markdown 短文，不要标题或实体引用。',
    inputSchema: validator(submitReportSchema), modelInputSchema: submitReportSchema,
    execute: (params) => {
      capture(params);
      return Promise.resolve({ accepted: true });
    },
  };
}

const memoryScopeSchema = Type.Union(
  AGENT_MEMORY_SCOPES.map((s) => Type.Literal(s)),
);
const memoryKindSchema = Type.Union([
  Type.Literal('preference'),
  Type.Literal('pattern'),
  Type.Literal('correction'),
]);

/**
 * Memory governance: the distill pass submits an operation stream over the
 * existing memories (merge/rewrite, evict, add, keep) instead of a bare
 * append list. Ids must come from the provided existing-memory list.
 */
export const submitMemoriesSchema = Type.Object({
  /** Ids of existing memories to keep as-is (prompt-side constraint only). */
  keep: Type.Optional(Type.Array(Type.String(), { maxItems: 30 })),
  /** Merge/rewrite an existing memory by id. */
  update: Type.Optional(
    Type.Array(
      Type.Object({
        id: Type.String(),
        content: Type.String({ minLength: 1, maxLength: 300 }),
        scope: Type.Optional(Type.Array(memoryScopeSchema, { maxItems: 6 })),
      }),
      { maxItems: 30 },
    ),
  ),
  /** New memories distilled from recent feedback. */
  add: Type.Optional(
    Type.Array(
      Type.Object({
        kind: memoryKindSchema,
        content: Type.String({ minLength: 1, maxLength: 300 }),
        scope: Type.Optional(Type.Array(memoryScopeSchema, { maxItems: 6 })),
      }),
      { maxItems: 5 },
    ),
  ),
  /** Ids of existing memories to evict (outdated or contradicted). */
  drop: Type.Optional(Type.Array(Type.String(), { maxItems: 30 })),
});
export type SubmitMemoriesArgs = Static<typeof submitMemoriesSchema>;

export function submitMemoriesTool(capture: (args: SubmitMemoriesArgs) => void): ProposalTool<typeof submitMemoriesSchema> {
  return {
    name: 'submit_memories',
    version: '1', effect: 'none', terminatesTurn: true,
    description:
      '整理现有长期记忆：update 合并或改写语义重复/表述不佳的条目，drop 淘汰过时或与近期反馈矛盾的条目，add 新增（≤5 条，preference/pattern/correction），keep 之外未被 update/drop 的条目原样保留。标注「用户手写」的条目不得 update/drop。',
    inputSchema: validator(submitMemoriesSchema), modelInputSchema: submitMemoriesSchema,
    execute: (params) => {
      capture(params);
      return Promise.resolve({ accepted: true });
    },
  };
}

const rhythmFacetSchema = Type.Union([
  Type.Literal('peak_hours'),
  Type.Literal('low_weekday'),
  Type.Literal('task_grain'),
  Type.Literal('defer_theme'),
]);

export const submitRhythmSchema = Type.Object({
  entries: Type.Array(
    Type.Object({
      facet: rhythmFacetSchema,
      text: Type.String({ minLength: 1, maxLength: 80 }),
    }),
    { maxItems: 4 },
  ),
});
export type SubmitRhythmArgs = Static<typeof submitRhythmSchema>;

export function submitRhythmTool(capture: (args: SubmitRhythmArgs) => void): ProposalTool<typeof submitRhythmSchema> {
  return {
    name: 'submit_rhythm_profile',
    version: '1', effect: 'none', terminatesTurn: true,
    description: '只提交材料允许的节奏画像句子。已删除的种类不要提交。没有依据的种类不要提交。',
    inputSchema: validator(submitRhythmSchema), modelInputSchema: submitRhythmSchema,
    execute: (params) => {
      capture(params);
      return Promise.resolve({ accepted: true });
    },
  };
}

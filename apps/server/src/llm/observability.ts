import { AsyncLocalStorage } from 'node:async_hooks';
import { createHmac, randomUUID } from 'node:crypto';
import {
  cloudConnector,
  createTraceReporter,
  type CloudTraceReporter,
  type CloudConnector,
  type TraceSpanInput,
  type TraceStatus,
} from '@soiljs/cloud';
import type { JsonValue } from '@soiljs/models';
import { config } from '../config.js';

export const REDACT_FIELDS = [
  'apiKey',
  'apiKeyEnc',
  'decryptedApiKey',
  'authorization',
  'cookie',
  'email',
  'userEmail',
  'password',
  'token',
  'secret',
  'headers',
  'rawResponse',
];
let reporter: CloudTraceReporter | undefined;
let connector: CloudConnector | undefined;
let initialized = false;
export function initializeObservability(runtimeName: string): CloudConnector | undefined {
  if (initialized) return connector;
  initialized = true;
  if (process.env.AF_CLOUD_ENABLED !== 'true') return undefined;
  const endpoint = process.env.AF_CLOUD_ENDPOINT ?? 'https://af.aimo.plus';
  if (process.env.AF_CLOUD_INGEST_TOKEN)
    reporter = createTraceReporter({
      endpoint,
      token: process.env.AF_CLOUD_INGEST_TOKEN,
      producer: 'vital',
      payloadMode: 'redacted_full',
      redactFields: REDACT_FIELDS,
    });
  if (process.env.AF_CLOUD_RUNTIME_TOKEN)
    connector = cloudConnector({
      endpoint,
      token: process.env.AF_CLOUD_RUNTIME_TOKEN,
      // One logical runtime per process. ephemeral open() still mints a new instanceId.
      runtimeId: runtimeName,
      runtimeName,
      ephemeral: true,
      configuration: { mode: 'code' },
      commands: {
        allowRemoteApproval: false,
        allowRemoteCancel: false,
        allowRemoteSteer: false,
        allowRemoteResume: false,
      },
      observability: {
        payloadMode: 'redacted_full',
        streamRealtimeDeltas: false,
        artifacts: { mode: 'none' },
        redactFields: REDACT_FIELDS,
      },
    });
  return connector;
}
export function pseudonym(userId: string): string {
  return createHmac('sha256', process.env.AF_CLOUD_USER_HASH_SECRET || config.JWT_SECRET)
    .update(`vital-user:${userId}`)
    .digest('hex');
}
/** Scrub the actual decrypted secret even if echoed by a provider in plain text. */
export function scrub<T>(value: T, secrets: readonly string[]): T {
  if (value === undefined) return value;
  const serialized = JSON.stringify(value);
  let clean = serialized;
  for (const secret of secrets)
    if (secret) clean = clean.split(JSON.stringify(secret).slice(1, -1)).join('[REDACTED]');
  return JSON.parse(clean) as T;
}
function asRecord(value: unknown): Record<string, unknown> | undefined {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return undefined;
  return value as Record<string, unknown>;
}
function readString(record: Record<string, unknown> | undefined, key: string): string | undefined {
  const value = record?.[key];
  return typeof value === 'string' && value.length > 0 ? value.slice(0, 1024) : undefined;
}
function safeDetails(source: Record<string, unknown> | undefined, httpStatus?: number): JsonValue | undefined {
  const details: Record<string, JsonValue> = {};
  const reason = readString(source, 'reason');
  const nextAttemptAt = readString(source, 'nextAttemptAt');
  const status =
    typeof source?.httpStatus === 'number' && Number.isInteger(source.httpStatus)
      ? source.httpStatus
      : httpStatus;
  if (reason) details.reason = reason;
  if (nextAttemptAt) details.nextAttemptAt = nextAttemptAt;
  if (status !== undefined) details.httpStatus = status;
  return Object.keys(details).length ? details : undefined;
}
/**
 * Plain JSON error for a trace. Keeps code, message, reason, requestStage, and
 * safe details only — never a stack, vendor body, or decrypted key.
 */
export function serializeTraceError(error: unknown, secrets: readonly string[]): JsonValue {
  return scrub(extractTraceError(error), secrets);
}
function extractTraceError(error: unknown): JsonValue {
  if (typeof error === 'string') return { message: error.slice(0, 1024) || 'Unknown error' };
  const record = asRecord(error);
  if (!record) return { message: 'Unknown error' };
  const nested = asRecord(record.record);
  const message =
    (error instanceof Error && error.message ? error.message.slice(0, 1024) : undefined) ||
    readString(record, 'message') ||
    readString(nested, 'message') ||
    'Unknown error';
  const requestStage = readString(record, 'requestStage') ?? readString(nested, 'requestStage');
  if (error instanceof Error && error.name === 'LostAgentJobLeaseError')
    return compact({ code: 'VITAL_LEASE_LOST', message, requestStage });
  if (
    typeof record.reason === 'string' &&
    (record.nextAttemptAt instanceof Date || error instanceof Error && error.name === 'DeferredAgentJobError')
  ) {
    const nextAttemptAt =
      record.nextAttemptAt instanceof Date
        ? record.nextAttemptAt.toISOString()
        : readString(asRecord(record.details) ?? nested, 'nextAttemptAt');
    return compact({
      code: readString(record, 'code') ?? readString(nested, 'code') ?? 'VITAL_DEFERRED',
      message,
      reason: record.reason.slice(0, 1024),
      requestStage,
      details: safeDetails(asRecord(record.details) ?? asRecord(nested?.details), undefined) ??
        (nextAttemptAt
          ? { reason: record.reason.slice(0, 1024), nextAttemptAt }
          : { reason: record.reason.slice(0, 1024) }),
    });
  }
  const code = readString(record, 'code') ?? readString(nested, 'code');
  const reason = readString(record, 'reason') ?? readString(nested, 'reason');
  const httpStatus =
    typeof record.status === 'number' &&
    Number.isInteger(record.status) &&
    record.status >= 100 &&
    record.status <= 599
      ? record.status
      : undefined;
  const details = safeDetails(asRecord(record.details) ?? asRecord(nested?.details), httpStatus);
  const detailReason =
    details && typeof details === 'object' && !Array.isArray(details)
      ? readString(details, 'reason')
      : undefined;
  return compact({
    code: code ?? (error instanceof Error && error.name !== 'Error' ? error.name.slice(0, 128) : undefined),
    message,
    reason: reason ?? detailReason,
    requestStage,
    details,
  });
}
function compact(fields: Record<string, JsonValue | undefined>): JsonValue {
  const out: Record<string, JsonValue> = {};
  for (const [key, value] of Object.entries(fields)) if (value !== undefined) out[key] = value;
  return out;
}
/** Daily model budget, whether it arrives as a job error, host record, or already serialized. */
export function isDailyModelBudget(error: unknown): boolean {
  const seen = new Set<unknown>();
  const visit = (value: unknown): boolean => {
    if (!value || typeof value !== 'object' || seen.has(value)) return false;
    seen.add(value);
    const record = value as Record<string, unknown>;
    if (record.reason === 'DAILY_MODEL_BUDGET' || record.code === 'DAILY_MODEL_BUDGET') return true;
    return visit(record.details) || (record.record !== value && visit(record.record));
  };
  return visit(error);
}
export interface TraceFinishOptions {
  stopReason?: string;
  error?: unknown;
  input?: unknown;
  output?: unknown;
}
export interface TraceAnnotation {
  input?: unknown;
  output?: unknown;
  hostSessionId?: string;
  hostRunId?: string;
  tags?: readonly string[];
  metadata?: Record<string, unknown>;
}

/**
 * Console observation session. Grouping key only.
 * It is not the Runtime session, and it must not be copied into hostSessionId or hostRunId.
 */
export interface ObservationSession {
  namespace: string;
  sessionId: string;
  metadata?: Record<string, unknown>;
}

/** One async context. An outer session keeps its namespace and session id. */
const observationStorage = new AsyncLocalStorage<ObservationSession>();

export function currentObservationSession(): ObservationSession | undefined {
  return observationStorage.getStore();
}

/**
 * Bind traces created while `fn` runs to this session.
 * The store is per async context, so concurrent requests do not share it.
 * A session already established by the caller wins; extra metadata is merged under that key.
 */
export function runWithObservationSession<T>(session: ObservationSession, fn: () => T): T {
  const namespace = session.namespace.trim();
  const sessionId = session.sessionId.trim();
  if (!namespace || !sessionId) return fn();
  const next: ObservationSession = {
    namespace,
    sessionId,
    ...(session.metadata ? { metadata: session.metadata } : {}),
  };
  const outer = observationStorage.getStore();
  if (!outer) return observationStorage.run(next, fn);
  if (!next.metadata) return fn();
  return observationStorage.run(
    {
      namespace: outer.namespace,
      sessionId: outer.sessionId,
      metadata: { ...outer.metadata, ...next.metadata },
    },
    fn,
  );
}
function plainJson(value: unknown, secrets: readonly string[]): JsonValue | undefined {
  try {
    return scrub(jsonValue(value), secrets);
  } catch {
    return undefined;
  }
}

/** The open turn, and the tool span a nested model call should hang from. */
interface TraceFrame {
  trace: ModelTrace;
  parentSpanId?: string;
}
const traceStorage = new AsyncLocalStorage<TraceFrame>();

/** Trace owned by the active foundation turn, when this call is running inside one. */
export function currentModelTrace(): ModelTrace | undefined {
  return traceStorage.getStore()?.trace;
}

/** Keep every span added by this turn on one trace. Nested entry does not clear the tool parent. */
export function runWithModelTrace<T>(trace: ModelTrace, fn: () => T): T {
  if (traceStorage.getStore()?.trace === trace) return fn();
  return traceStorage.run({ trace }, fn);
}

/** Parent spans opened while `fn` runs to this span. The span itself is recorded by the caller. */
export function withTraceParent<T>(parentSpanId: string, fn: () => T): T {
  const frame = traceStorage.getStore();
  if (!frame) return fn();
  return traceStorage.run({ trace: frame.trace, parentSpanId }, fn);
}

export class ModelTrace {
  readonly id = randomUUID();
  readonly startedAt = new Date().toISOString();
  readonly spans: TraceSpanInput[] = [];
  private ended = false;
  private traceInput: JsonValue | undefined;
  private traceOutput: JsonValue | undefined;
  private hostSessionId: string | undefined;
  private hostRunId: string | undefined;
  private sessionNamespace: string | undefined;
  private sessionId: string | undefined;
  private tags = ['vital'];
  private metadata: Record<string, unknown> = {};
  constructor(
    readonly name: string,
    readonly userId: string,
    readonly secrets: readonly string[],
    readonly agent = false,
    accountName?: string,
  ) {
    // Console filter. metadata.userId stays the pseudonym.
    const tag = accountName?.trim();
    if (tag) this.annotate({ tags: [tag] });
    // Captured now, so a later Runtime hostSessionId cannot become the grouping key.
    this.captureObservation(currentObservationSession());
  }
  private captureObservation(session: ObservationSession | undefined): void {
    const namespace = session?.namespace.trim() ?? '';
    const sessionId = session?.sessionId.trim() ?? '';
    if (!namespace || !sessionId) return;
    this.sessionNamespace = namespace;
    this.sessionId = sessionId;
    if (session?.metadata && Object.keys(session.metadata).length > 0)
      this.annotate({ metadata: session.metadata });
  }
  annotate(fields: TraceAnnotation): void {
    if (fields.input !== undefined) this.traceInput = plainJson(fields.input, this.secrets);
    if (fields.output !== undefined) this.traceOutput = plainJson(fields.output, this.secrets);
    if (fields.hostSessionId) {
      const sessionId = plainJson(fields.hostSessionId, this.secrets);
      if (typeof sessionId === 'string' && sessionId) this.hostSessionId = sessionId;
    }
    if (fields.hostRunId) {
      const runId = plainJson(fields.hostRunId, this.secrets);
      if (typeof runId === 'string' && runId) this.hostRunId = runId;
    }
    for (const tag of fields.tags ?? []) {
      const clean = plainJson(tag, this.secrets);
      if (typeof clean === 'string' && clean && !this.tags.includes(clean)) this.tags.push(clean);
    }
    if (fields.metadata) {
      const clean = plainJson(fields.metadata, this.secrets);
      if (clean && typeof clean === 'object' && !Array.isArray(clean))
        this.metadata = { ...this.metadata, ...clean };
    }
  }
  add(span: TraceSpanInput): void {
    const frame = traceStorage.getStore();
    const parentSpanId =
      span.parentSpanId ??
      (frame?.trace === this ? frame.parentSpanId : undefined) ??
      (this.agent ? this.id : undefined);
    this.spans.push(
      scrub({ ...span, ...(parentSpanId ? { parentSpanId } : {}) }, this.secrets),
    );
  }
  finish(status: TraceStatus | 'budget_exhausted', options?: string | TraceFinishOptions): void {
    if (this.ended) return;
    this.ended = true;
    const opts: TraceFinishOptions = typeof options === 'string' ? { stopReason: options } : options ?? {};
    if (opts.input !== undefined) this.traceInput = plainJson(opts.input, this.secrets);
    if (opts.output !== undefined) this.traceOutput = plainJson(opts.output, this.secrets);
    const error = opts.error === undefined ? undefined : serializeTraceError(opts.error, this.secrets);
    const reported =
      isDailyModelBudget(opts.error) || status === 'budget_exhausted' ? 'budget_exhausted' : status;
    const spanStatus: TraceStatus = reported === 'budget_exhausted' ? 'failed' : reported;
    const endedAt = new Date().toISOString();
    if (this.agent)
      this.spans.unshift(
        scrub(
          {
            kind: 'agent',
            spanId: this.id,
            name: this.name,
            status: spanStatus,
            startedAt: this.startedAt,
            endedAt,
            ...(error !== undefined ? { error } : {}),
            ...(this.traceOutput !== undefined ? { output: this.traceOutput } : {}),
            attributes: {
              agentId: this.name,
              stepCount: this.spans.length,
              ...(opts.stopReason ? { stopReason: opts.stopReason } : {}),
            },
          },
          this.secrets,
        ),
      );
    reporter?.report({
      externalTraceId: this.id,
      updateId: `${this.id}:1`,
      revision: 1,
      name: this.name,
      status: reported,
      startedAt: this.startedAt,
      endedAt,
      ...(this.sessionNamespace && this.sessionId
        ? { sessionNamespace: this.sessionNamespace, sessionId: this.sessionId }
        : {}),
      ...(this.hostSessionId ? { hostSessionId: this.hostSessionId } : {}),
      ...(this.hostRunId ? { hostRunId: this.hostRunId } : {}),
      metadata: { ...this.metadata, userId: pseudonym(this.userId) },
      tags: this.tags,
      ...(this.traceInput !== undefined ? { input: this.traceInput } : {}),
      ...(this.traceOutput !== undefined ? { output: this.traceOutput } : {}),
      ...(error !== undefined ? { error } : {}),
      spans: this.spans,
    });
  }
}
export async function flushObservability(): Promise<void> {
  await Promise.allSettled([connector?.flush(3000), reporter?.flush(3000)]);
  await Promise.allSettled([
    connector?.close({ flushTimeoutMs: 0 }),
    reporter?.close({ flushTimeoutMs: 0 }),
  ]);
}

/** Only JSON-safe copies cross observability/runtime persistence boundaries. */
export function jsonValue(value: unknown): JsonValue {
  return JSON.parse(JSON.stringify(value ?? null)) as JsonValue;
}

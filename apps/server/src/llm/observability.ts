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
export class ModelTrace {
  readonly id = randomUUID();
  readonly startedAt = new Date().toISOString();
  readonly spans: TraceSpanInput[] = [];
  private ended = false;
  constructor(
    readonly name: string,
    readonly userId: string,
    readonly secrets: readonly string[],
    readonly agent = false,
  ) {}
  add(span: TraceSpanInput): void {
    this.spans.push(
      scrub({ ...span, ...(this.agent ? { parentSpanId: this.id } : {}) }, this.secrets),
    );
  }
  finish(status: TraceStatus, stopReason?: string): void {
    if (this.ended) return;
    this.ended = true;
    const endedAt = new Date().toISOString();
    if (this.agent)
      this.spans.unshift({
        kind: 'agent',
        spanId: this.id,
        name: this.name,
        status,
        startedAt: this.startedAt,
        endedAt,
        attributes: {
          agentId: this.name,
          stepCount: this.spans.length,
          ...(stopReason ? { stopReason } : {}),
        },
      });
    reporter?.report({
      externalTraceId: this.id,
      updateId: `${this.id}:1`,
      revision: 1,
      name: this.name,
      status,
      startedAt: this.startedAt,
      endedAt,
      metadata: { userId: pseudonym(this.userId) },
      tags: ['vital'],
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

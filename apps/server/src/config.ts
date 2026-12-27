import {
  DEFAULT_DAILY_MODEL_CALL_LIMIT,
  MAX_DAILY_MODEL_CALL_LIMIT,
  MIN_DAILY_MODEL_CALL_LIMIT,
} from '@vital/dto';
import { config as loadEnv } from 'dotenv';
import { z } from 'zod';

// Test runs load only .env.test: falling back to the dev .env would leak real
// service credentials (Qdrant/Meili/DashScope) into the test environment.
loadEnv({
  path:
    process.env.NODE_ENV === 'test'
      ? ['.env.test']
      : [`.env.${process.env.NODE_ENV ?? 'development'}`, '.env'],
});

const boolEnum = z.enum(['true', 'false']).transform((value) => value === 'true');

function optionalNonEmpty<T extends z.ZodTypeAny>(schema: T) {
  return z.preprocess((value) => (value === '' ? undefined : value), schema.optional());
}

export const envSchema = z.object({
  NODE_ENV: z.enum(['development', 'test', 'production']).default('development'),
  PORT: z.coerce.number().default(3010),
  LOG_LEVEL: z.enum(['debug', 'info', 'warn', 'error']).default('info'),
  PG_HOST: z.string().min(1),
  PG_PORT: z.coerce.number().default(5432),
  PG_USER: z.string().min(1),
  PG_PASSWORD: z.string().min(1),
  PG_DATABASE: z.string().min(1),
  PG_SSL: boolEnum.default('false'),
  JWT_SECRET: z.string().min(32),
  COOKIE_SECRET: z.string().min(32),
  ACCESS_TOKEN_TTL_SECONDS: z.coerce.number().int().positive().default(900),
  REFRESH_TOKEN_TTL_DAYS: z.coerce.number().int().positive().default(30),
  ATTACHMENT_S3_BUCKET: z.string().min(1),
  ATTACHMENT_S3_PREFIX: z.string().default('dev/attachments'),
  ATTACHMENT_S3_ENDPOINT: z.string().optional(),
  ATTACHMENT_S3_REGION: z.string().default('us-east-1'),
  ATTACHMENT_S3_ACCESS_KEY_ID: z.string().min(1),
  ATTACHMENT_S3_SECRET_ACCESS_KEY: z.string().min(1),
  // Never z.coerce.boolean(): the string 'false' would become true.
  ATTACHMENT_S3_IS_PUBLIC: z
    .enum(['true', 'false'])
    .default('false')
    .transform((value) => value === 'true')
    .refine((value) => !value, {
      message: 'PUBLIC_BUCKET_UNSUPPORTED: MVP 仅支持私有桶',
    }),
  PRESIGN_GET_TTL_SECONDS: z.coerce
    .number()
    .int()
    .min(1)
    .max(7 * 24 * 3600)
    .default(6 * 3600),
  PRESIGN_PUT_TTL_SECONDS: z.coerce.number().int().min(1).default(900),
  SWEEPER_INTERVAL_MS: z.coerce.number().int().min(60_000).default(3_600_000),
  SWEEPER_DRY_RUN: boolEnum.default('true'),
  MEDIA_UPLOADING_TTL_HOURS: z.coerce.number().int().min(1).default(24),
  // Slightly under the S3 tmp/ lifecycle (7d) so ready-but-unbound rows flip
  // to orphaned before the object 404s.
  MEDIA_TMP_READY_TTL_DAYS: z.coerce.number().int().min(1).default(6),
  // Comma-separated CIDR/IP appended to loopback + docker 172.16.0.0/12.
  // Set this to the entry reverse proxy. Empty trusts only loopback and the docker bridge.
  TRUST_PROXY_EXTRA: z.string().default(''),
  WEB_ORIGIN: z.string().url().default('http://localhost:5180'),
  COOKIE_SECURE: boolEnum.default('false'),
  // All five empty: email/password only. A partial or invalid set stays off.
  OIDC_ISSUER: optionalNonEmpty(z.string()),
  OIDC_CLIENT_ID: optionalNonEmpty(z.string()),
  OIDC_CLIENT_SECRET: optionalNonEmpty(z.string()),
  OIDC_REDIRECT_URI: optionalNonEmpty(z.string()),
  OIDC_AUDIENCE: optionalNonEmpty(z.string()),
  OIDC_SCOPES: optionalNonEmpty(z.string()),
  OIDC_ADMIN_USER: optionalNonEmpty(z.string()),
  OIDC_ADMIN_PASSWORD: optionalNonEmpty(z.string()),
  MEOW_BASE_URL: z.string().url().default('https://api.chuckfang.com'),
  // AppGallery Connect app OAuth client. Empty disables Huawei push.
  HUAWEI_PUSH_CLIENT_ID: optionalNonEmpty(z.string().min(1)),
  HUAWEI_PUSH_CLIENT_SECRET: optionalNonEmpty(z.string().min(1)),
  // HarmonyOS Push Kit v3 service account JSON, mounted outside the repository.
  HARMONY_PUSH_ACCOUNT_FILE: optionalNonEmpty(z.string().min(1)),
  HARMONY_PUSH_PROJECT_ID: optionalNonEmpty(z.string().regex(/^\d+$/)),
  // Comma-separated service accounts for other Huawei projects, such as the test bundle.
  HARMONY_PUSH_EXTRA_ACCOUNT_FILES: optionalNonEmpty(z.string().min(1)),
  NOTIFY_ICON_URL: z.string().url().optional(),
  WORKER_POLL_MS: z.coerce.number().int().min(1_000).default(15_000),
  WORKER_CLAIM_LIMIT: z.coerce.number().int().min(1).max(100).default(20),
  WORKER_HEAL_INTERVAL_MS: z.coerce.number().int().min(10_000).default(300_000),
  // Headless browser for the link-only inbox fallback. A missing binary uses plain HTTP.
  OBSCURA_BIN: z.preprocess(
    (value) => (value === '' || value === undefined ? 'obscura' : value),
    z.string().min(1),
  ),
  AGENT_ENABLED: boolEnum.default('true'),
  /** Sidebar chat. Independent of AGENT_ENABLED. Set false to hide the rail entry. */
  AGENT_CHAT_ENABLED: boolEnum.default('true'),
  /** Thread hosting. Off: no new drafts/activations; GET/pause/resume/end/purge still work. */
  CONTINUITY_ENABLED: boolEnum.default('false'),
  AGENT_LEASE_MS: z.coerce.number().int().min(1000).default(300_000),
  AGENT_HEARTBEAT_MS: z.coerce.number().int().min(100).default(30_000),
  // Seeded onto new accounts. Each user can change it in Settings → 偏好.
  AGENT_DAILY_MODEL_CALL_LIMIT: z.coerce
    .number()
    .int()
    .min(MIN_DAILY_MODEL_CALL_LIMIT)
    .max(MAX_DAILY_MODEL_CALL_LIMIT)
    .default(DEFAULT_DAILY_MODEL_CALL_LIMIT),
  AGENT_CONCURRENCY: z.coerce.number().int().min(1).max(100).default(4),
  AGENT_MAX_ATTEMPTS: z.coerce.number().int().min(1).default(8),
  AGENT_RETRY_MAX_AGE_MS: z.coerce.number().int().min(1000).default(172_800_000),
  AGENT_CRITIC_ENABLED: boolEnum.default('false'),
  AGENT_SCHEDULER_INTERVAL_MS: z.coerce.number().int().min(10_000).default(30_000),
  AGENT_UNDO_WINDOW_HOURS: z.coerce.number().int().min(1).default(24),
  AGENT_CLUSTER_MIN_UNASSIGNED: z.coerce.number().int().min(1).default(4),
  // Retrieval infrastructure (embedding / rerank / Qdrant / Meilisearch). All
  // optional: missing pieces degrade the matching capability to null clients.
  DASHSCOPE_API_KEY: z.string().min(1).optional(),
  DASHSCOPE_BASE_URL: z.string().url().default('https://dashscope.aliyuncs.com/api/v1'),
  EMBEDDING_MODEL: z.string().min(1).default('qwen3-vl-embedding'),
  EMBEDDING_DIMENSIONS: z.coerce.number().int().positive().default(2560),
  RERANK_MODEL: z.string().min(1).default('qwen3.7-text-rerank'),
  QDRANT_URL: z.string().url().optional(),
  QDRANT_API_KEY: z.string().min(1).optional(),
  MEILI_URL: z.string().url().optional(),
  MEILI_ADMIN_KEY: z.string().min(1).optional(),
  // Isolates Qdrant collections / Meili indexes on a shared cluster.
  // Unset → development=dev, production=prod, test=test.
  RETRIEVAL_NAMESPACE: z
    .string()
    .regex(/^[a-z][a-z0-9]{0,31}$/)
    .optional(),
  // Android in-app update reads GitHub Releases. Unset repo disables the
  // endpoint in tests; non-test falls back to ximing/vital.
  GITHUB_RELEASES_REPO: optionalNonEmpty(z.string().regex(/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/)),
  GITHUB_RELEASES_TOKEN: optionalNonEmpty(z.string().min(1)),
  ANDROID_RELEASE_MIN_VERSION_CODE: optionalNonEmpty(z.coerce.number().int().positive()),
});

export const config = envSchema.parse(process.env);
export type Config = z.infer<typeof envSchema>;

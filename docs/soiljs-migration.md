# Soil runtime and cloud observability

Vital owns its provider/model catalog in `apps/server/src/llm/catalog.ts` and volume price tiers in `catalog-tiers.ts`. These are a migration snapshot, not a live price feed. Unknown model IDs are accepted; unknown prices remain null until the account supplies pricing. Input usage already includes cache reads and writes. Billing subtracts those subsets before applying their separate rates, and keeps missing counts distinct from zero.

`llm/models.ts` binds the native Soil protocols. The Foundation exports for Moonshot and Zhipu are named `kimiChat` and `glmChat`. OpenAI sampling/native parameters select the compatible protocol with an explicit OpenAI URL. Strict protocols reject unsupported options. All protocols, including Gemini, use the same pinned fetch with DNS validation, original TLS hostname and redirect rejection. Credentials are supplied explicitly, never inferred from vendor environment variables.

`llm/model-transport.ts` owns admission, the PostgreSQL usage transaction, physical calls and once-only finalization. Budget/lease admission precedes network dispatch. Runtime-facing admission errors use `HostControlError`; the host reconstructs Vital deferral, job lease and application errors without confusing them with Foundation storage lease errors. Call closures preserve the owning execution/job async context.

`agent/runtime-host.ts` opens one memory-backed Runtime per process. Registered definitions hold schemas and resolvers; opaque per-Turn IDs select process-local models, prompts, tool handlers and mutation gates. Bindings are removed after settlement. Proposal tools terminate successful turns without another model call. Chat executes sequentially with a pre-dispatch limit of 12 tool calls. Full business results feed persistence/UI; the model receives a captured projection capped at 8,000 characters. Runtime state is intentionally ephemeral and does not replace Vital's PostgreSQL job/budget/effects ledger.

## Production configuration

Optional values in `.env` are inherited by API and worker through both production Compose files:

```dotenv
AF_CLOUD_ENABLED=true
AF_CLOUD_ENDPOINT=https://af.aimo.plus
AF_CLOUD_RUNTIME_TOKEN=<runtime token>
AF_CLOUD_INGEST_TOKEN=<soil_ing_* key with traces:write>
AF_CLOUD_USER_HASH_SECRET=<stable random server-side secret>
```

Use a different credential for each channel. Either token can be omitted to disable that channel. With the global flag off, neither channel opens. The user hash salt falls back to the server JWT secret; rotating either changes pseudonymous user IDs. Never use an email or model API key as the hash salt.

Channel A is an ephemeral `cloudConnector`, named `vital-api` or `vital-worker`, with code-owned configuration, redacted payloads, no realtime text export, no artifact uploads, and all four remote command permissions disabled. Runtime authorization independently rejects `cloud_console`. Fresh runtime identity on every boot prevents event sequence conflicts with memory storage.

Channel B is the nonblocking `createTraceReporter` ingest queue. Standalone calls and multi-step runs report agent/generation/tool spans with one generation per physical call. Tool spans distinguish business data from model presentation. Known decrypted key values are scrubbed before export, in addition to named secret/header/email fields. Trace metadata uses HMAC-SHA256 pseudonyms. Raw vendor responses and auth headers are not reported.

Shutdown stops new work, waits for active work and usage finalizers, flushes both channels concurrently for up to 3 seconds, closes the connectors and Runtime, then ends the PostgreSQL pool. Offline export cannot fail requests. These queues are best effort and process-local; a process crash or permanent rejection can lose observations.

## Switch the matched local tarballs to npm 0.2.0

The migration intentionally uses four `file:/tmp/soiljs-tarballs/soiljs-*-0.1.0.tgz` dependencies. They work on the integration machine; external builds require those same files until publication.

After all four packages are published, set each of the following entries to exactly `"0.2.0"` in **both** `apps/server/package.json` → `dependencies` and root `package.json` → `pnpm.overrides`:

```json
"@soiljs/spi": "0.2.0",
"@soiljs/models": "0.2.0",
"@soiljs/agent": "0.2.0",
"@soiljs/cloud": "0.2.0"
```

Run `pnpm install`, commit `pnpm-lock.yaml`, and rerun typecheck, lint, build and server tests before building the production image. Do not update only the direct dependencies: overrides currently ensure transitive SPI/models also resolve to the matched local builds. TypeBox remains a direct dependency for execution validation.

Offline tests cover HTTP/WSS contracts and secret redaction; they do not establish live vendor or deployed af.aimo.plus interoperability. Production tokens are configured by the deployment operator and are never committed.

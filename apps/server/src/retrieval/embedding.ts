import { ensure2xx, isLlmGatewayBase, requestJson, RetrievalError } from './http.js';
import { withRetrievalTelemetry } from './telemetry.js';

export interface EmbeddingClientOptions {
  apiKey: string;
  baseUrl: string;
  model: string;
  dimensions: number;
  timeoutMs?: number;
}

export interface EmbeddingClient {
  embedTexts(texts: string[], opts?: { userId?: string }): Promise<number[][]>;
}

/** DashScope multimodal-embedding caps one request at 20 content items. */
const MAX_BATCH_SIZE = 20;

function asNumberVector(value: unknown): number[] | null {
  if (!Array.isArray(value)) return null;
  const vector: number[] = [];
  for (const item of value as unknown[]) {
    if (typeof item !== 'number') return null;
    vector.push(item);
  }
  return vector;
}

interface ParsedEmbeddingResponse {
  vectors: number[][];
  promptTokens: number;
}

function promptTokensFromUsage(usage: unknown): number {
  const record = usage as
    | { prompt_tokens?: unknown; input_tokens?: unknown; total_tokens?: unknown }
    | undefined;
  if (typeof record?.prompt_tokens === 'number') return record.prompt_tokens;
  if (typeof record?.input_tokens === 'number') return record.input_tokens;
  if (typeof record?.total_tokens === 'number') return record.total_tokens;
  return 0;
}

// Native DashScope: output.embeddings[]. Gateway: OpenAI data[].embedding.
function parseEmbeddingResponse(json: unknown, expectedCount: number): ParsedEmbeddingResponse {
  const root = json as { data?: unknown; output?: { embeddings?: unknown }; usage?: unknown };
  const embeddings = Array.isArray(root.data) ? root.data : root.output?.embeddings;
  if (!Array.isArray(embeddings)) {
    throw new RetrievalError('BAD_RESPONSE', 'embedding response missing embeddings');
  }
  const rows = (embeddings as unknown[]).map((item, position) => {
    const record = item as { index?: unknown; embedding?: unknown };
    const vector = asNumberVector(record.embedding);
    if (vector === null) {
      throw new RetrievalError('BAD_RESPONSE', 'embedding item missing numeric embedding vector');
    }
    return { index: typeof record.index === 'number' ? record.index : position, vector };
  });
  if (rows.length !== expectedCount) {
    throw new RetrievalError(
      'BAD_RESPONSE',
      `embedding count mismatch: expected ${String(expectedCount)}, got ${String(rows.length)}`,
    );
  }
  rows.sort((a, b) => a.index - b.index);
  return { vectors: rows.map((row) => row.vector), promptTokens: promptTokensFromUsage(root.usage) };
}

/** 百炼多模态独立向量（纯文本用法），按输入顺序返回向量。 */
export function createEmbeddingClient(options: EmbeddingClientOptions): EmbeddingClient {
  const baseUrl = options.baseUrl.replace(/\/$/, '');
  const gateway = isLlmGatewayBase(baseUrl);
  const url = gateway
    ? `${baseUrl}/embeddings`
    : `${baseUrl}/services/embeddings/multimodal-embedding/multimodal-embedding`;

  async function embedBatch(texts: string[]): Promise<ParsedEmbeddingResponse> {
    const res = await requestJson('POST', url, {
      timeoutMs: options.timeoutMs,
      headers: {
        'content-type': 'application/json',
        authorization: `Bearer ${options.apiKey}`,
      },
      body: gateway
        ? { model: options.model, input: texts, dimensions: options.dimensions }
        : {
            model: options.model,
            input: { contents: texts.map((text) => ({ text })) },
            parameters: { dimension: options.dimensions },
          },
    });
    ensure2xx(res, 'dashscope embedding');
    return parseEmbeddingResponse(res.json, texts.length);
  }

  return {
    async embedTexts(texts, opts) {
      if (texts.length === 0) return [];
      return withRetrievalTelemetry(
        { userId: opts?.userId, capability: 'agent.embed', model: options.model },
        async () => {
          const vectors: number[][] = [];
          let promptTokens = 0;
          for (let start = 0; start < texts.length; start += MAX_BATCH_SIZE) {
            const batch = await embedBatch(texts.slice(start, start + MAX_BATCH_SIZE));
            vectors.push(...batch.vectors);
            promptTokens += batch.promptTokens;
          }
          return { result: vectors, promptTokens };
        },
      );
    },
  };
}

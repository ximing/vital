import { ensure2xx, isLlmGatewayBase, requestJson, RetrievalError } from './http.js';
import { withRetrievalTelemetry } from './telemetry.js';

export interface RerankClientOptions {
  apiKey: string;
  baseUrl: string;
  model: string;
  timeoutMs?: number;
}

export interface RerankResult {
  index: number;
  score: number;
}

export interface RerankClient {
  rerankTexts(
    query: string,
    documents: string[],
    topN: number,
    opts?: { userId?: string },
  ): Promise<RerankResult[]>;
}

interface ParsedRerankResponse {
  results: RerankResult[];
  promptTokens: number;
}

// Native DashScope: output.results[]. Gateway: top-level results[].
function parseRerankResponse(json: unknown): ParsedRerankResponse {
  const root = json as { results?: unknown; output?: { results?: unknown }; usage?: unknown };
  const results = Array.isArray(root.results) ? root.results : root.output?.results;
  if (!Array.isArray(results)) {
    throw new RetrievalError('BAD_RESPONSE', 'rerank response missing results');
  }
  const parsed = (results as unknown[]).map((item) => {
    const record = item as { index?: unknown; relevance_score?: unknown };
    if (typeof record.index !== 'number' || typeof record.relevance_score !== 'number') {
      throw new RetrievalError('BAD_RESPONSE', 'rerank result missing index / relevance_score');
    }
    return { index: record.index, score: record.relevance_score };
  });
  const usage = root.usage as { total_tokens?: unknown; prompt_tokens?: unknown } | undefined;
  const promptTokens =
    typeof usage?.total_tokens === 'number'
      ? usage.total_tokens
      : typeof usage?.prompt_tokens === 'number'
        ? usage.prompt_tokens
        : 0;
  return { results: parsed, promptTokens };
}

/** 百炼 text-rerank：对候选文档按 query 相关性精排。 */
export function createRerankClient(options: RerankClientOptions): RerankClient {
  const baseUrl = options.baseUrl.replace(/\/$/, '');
  const gateway = isLlmGatewayBase(baseUrl);
  const url = gateway
    ? `${baseUrl}/rerank`
    : `${baseUrl}/services/rerank/text-rerank/text-rerank`;

  return {
    async rerankTexts(query, documents, topN, opts) {
      if (documents.length === 0) return [];
      return withRetrievalTelemetry(
        { userId: opts?.userId, capability: 'agent.rerank', model: options.model },
        async () => {
          const res = await requestJson('POST', url, {
            timeoutMs: options.timeoutMs,
            headers: {
              'content-type': 'application/json',
              authorization: `Bearer ${options.apiKey}`,
            },
            body: gateway
              ? { model: options.model, query, documents, top_n: topN }
              : {
                  model: options.model,
                  input: { query, documents },
                  parameters: { top_n: topN, return_documents: false },
                },
          });
          ensure2xx(res, 'dashscope rerank');
          const parsed = parseRerankResponse(res.json);
          return { result: parsed.results, promptTokens: parsed.promptTokens };
        },
      );
    },
  };
}

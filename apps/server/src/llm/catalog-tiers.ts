import type { PriceTier } from './pricing.js';
/** Volume rates retained from Vital's catalog snapshot. */
export const CATALOG_TIERS: Record<string, PriceTier[]> = {
  "openai:gpt-5.4": [
    {
      "inputTokensAbove": 272000,
      "input": 5,
      "output": 22.5,
      "cacheRead": 0.5,
      "cacheWrite": 0
    }
  ],
  "openai:gpt-5.4-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 60,
      "output": 270,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openai:gpt-5.5": [
    {
      "inputTokensAbove": 272000,
      "input": 10,
      "output": 45,
      "cacheRead": 1,
      "cacheWrite": 0
    }
  ],
  "openai:gpt-5.5-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 60,
      "output": 270,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openai:gpt-5.6-luna": [
    {
      "inputTokensAbove": 272000,
      "input": 0.4,
      "output": 1.8,
      "cacheRead": 0.04,
      "cacheWrite": 0.5
    }
  ],
  "openai:gpt-5.6-sol": [
    {
      "inputTokensAbove": 272000,
      "input": 8,
      "output": 30,
      "cacheRead": 0.8,
      "cacheWrite": 10
    }
  ],
  "openai:gpt-5.6-terra": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 5
    }
  ],
  "openai:gpt-6-astra": [
    {
      "inputTokensAbove": 272000,
      "input": 20,
      "output": 75,
      "cacheRead": 2,
      "cacheWrite": 25
    }
  ],
  "openai:gpt-6-luna": [
    {
      "inputTokensAbove": 272000,
      "input": 0.2,
      "output": 0.75,
      "cacheRead": 0.02,
      "cacheWrite": 0.25
    }
  ],
  "openai:gpt-6-sol": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 15,
      "cacheRead": 0.4,
      "cacheWrite": 5
    }
  ],
  "openai:gpt-6.1-sol": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 15,
      "cacheRead": 0.2,
      "cacheWrite": 5
    }
  ],
  "openai:gpt-daybreak-blue-latest": [
    {
      "inputTokensAbove": 272000,
      "input": 8,
      "output": 30,
      "cacheRead": 0.8,
      "cacheWrite": 10
    }
  ],
  "anthropic:claude-haiku-5-5": [
    {
      "inputTokensAbove": 100000,
      "input": 0.5,
      "output": 2.5,
      "cacheRead": 0.05,
      "cacheWrite": 0.625
    }
  ],
  "google:deep-research-max-preview-04-2026": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 0
    }
  ],
  "google:deep-research-preview-04-2026": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 0
    }
  ],
  "google:gemini-2.5-computer-use-preview-10-2025": [
    {
      "inputTokensAbove": 200000,
      "input": 2.5,
      "output": 15,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "google:gemini-2.5-pro": [
    {
      "inputTokensAbove": 200000,
      "input": 2.5,
      "output": 15,
      "cacheRead": 0.25,
      "cacheWrite": 0
    }
  ],
  "google:gemini-3.1-pro-preview": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 0
    }
  ],
  "google:gemini-3.1-pro-preview-customtools": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 0
    }
  ],
  "openrouter:anthropic/claude-haiku-5.5": [
    {
      "inputTokensAbove": 100000,
      "input": 0.5,
      "output": 2.5,
      "cacheRead": 0.05,
      "cacheWrite": 0.625
    }
  ],
  "openrouter:anthropic/claude-sonnet-4": [
    {
      "inputTokensAbove": 200000,
      "input": 6,
      "output": 22.5,
      "cacheRead": 0.6,
      "cacheWrite": 7.5
    }
  ],
  "openrouter:anthropic/claude-sonnet-4.5": [
    {
      "inputTokensAbove": 200000,
      "input": 6,
      "output": 22.5,
      "cacheRead": 0.6,
      "cacheWrite": 7.5
    }
  ],
  "openrouter:~anthropic/claude-haiku-latest": [
    {
      "inputTokensAbove": 100000,
      "input": 0.5,
      "output": 2.5,
      "cacheRead": 0.05,
      "cacheWrite": 0.625
    }
  ],
  "openrouter:~google/gemini-pro-latest": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 0.375
    }
  ],
  "openrouter:~openai/gpt-astra-latest": [
    {
      "inputTokensAbove": 272000,
      "input": 20,
      "output": 75,
      "cacheRead": 2,
      "cacheWrite": 25
    }
  ],
  "openrouter:~openai/gpt-luna-latest": [
    {
      "inputTokensAbove": 272000,
      "input": 0.2,
      "output": 0.75,
      "cacheRead": 0.02,
      "cacheWrite": 0.25
    }
  ],
  "openrouter:~openai/gpt-sol-latest": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 15,
      "cacheRead": 0.2,
      "cacheWrite": 5
    }
  ],
  "openrouter:~openai/gpt-terra-latest": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 5
    }
  ],
  "openrouter:~x-ai/grok-latest": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 12,
      "cacheRead": 1,
      "cacheWrite": 0
    }
  ],
  "openrouter:anthropic/claude-haiku-5.5:batch": [
    {
      "inputTokensAbove": 100000,
      "input": 0.25,
      "output": 1.25,
      "cacheRead": 0.025,
      "cacheWrite": 0.3125
    }
  ],
  "openrouter:anthropic/claude-sonnet-4.5:batch": [
    {
      "inputTokensAbove": 200000,
      "input": 3,
      "output": 11.25,
      "cacheRead": 0.3,
      "cacheWrite": 3.75
    }
  ],
  "openrouter:bytedance-seed/seed-1.6": [
    {
      "inputTokensAbove": 128000,
      "input": 0.5,
      "output": 4,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:bytedance-seed/seed-1.6-flash": [
    {
      "inputTokensAbove": 128000,
      "input": 0.1,
      "output": 0.8,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:bytedance-seed/seed-2.0-code": [
    {
      "inputTokensAbove": 128000,
      "input": 1,
      "output": 6,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:bytedance-seed/seed-2.0-lite": [
    {
      "inputTokensAbove": 128000,
      "input": 0.5,
      "output": 4,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:bytedance-seed/seed-2.0-mini": [
    {
      "inputTokensAbove": 128000,
      "input": 0.2,
      "output": 0.8,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:google/gemini-2.5-pro": [
    {
      "inputTokensAbove": 200000,
      "input": 2.5,
      "output": 15,
      "cacheRead": 0.25,
      "cacheWrite": 0.375
    }
  ],
  "openrouter:google/gemini-2.5-pro-preview": [
    {
      "inputTokensAbove": 200000,
      "input": 2.5,
      "output": 15,
      "cacheRead": 0.25,
      "cacheWrite": 0.375
    }
  ],
  "openrouter:google/gemini-2.5-pro:batch": [
    {
      "inputTokensAbove": 200000,
      "input": 1.25,
      "output": 7.5,
      "cacheRead": 0.25,
      "cacheWrite": 0
    }
  ],
  "openrouter:google/gemini-3.1-pro-preview": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 0.375
    }
  ],
  "openrouter:google/gemini-3.1-pro-preview-customtools": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 0.375
    }
  ],
  "openrouter:google/gemini-3.1-pro-preview:batch": [
    {
      "inputTokensAbove": 200000,
      "input": 2,
      "output": 9,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.4": [
    {
      "inputTokensAbove": 272000,
      "input": 5,
      "output": 22.5,
      "cacheRead": 0.5,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.4-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 60,
      "output": 270,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.4-pro:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 30,
      "output": 135,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.4:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 2.5,
      "output": 11.25,
      "cacheRead": 0.25,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.5": [
    {
      "inputTokensAbove": 272000,
      "input": 10,
      "output": 45,
      "cacheRead": 1,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.5-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 60,
      "output": 270,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.5-pro:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 30,
      "output": 135,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.5:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 5,
      "output": 22.5,
      "cacheRead": 0.5,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.6-luna": [
    {
      "inputTokensAbove": 272000,
      "input": 0.4,
      "output": 1.8,
      "cacheRead": 0.04,
      "cacheWrite": 0.5
    }
  ],
  "openrouter:openai/gpt-5.6-luna-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 0.4,
      "output": 1.8,
      "cacheRead": 0.04,
      "cacheWrite": 0.5
    }
  ],
  "openrouter:openai/gpt-5.6-luna-pro:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 0.2,
      "output": 0.9,
      "cacheRead": 0.02,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.6-luna:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 0.2,
      "output": 0.9,
      "cacheRead": 0.02,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.6-sol": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 15,
      "cacheRead": 0.4,
      "cacheWrite": 5
    }
  ],
  "openrouter:openai/gpt-5.6-sol-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 15,
      "cacheRead": 0.4,
      "cacheWrite": 5
    }
  ],
  "openrouter:openai/gpt-5.6-sol-pro:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 2,
      "output": 7.5,
      "cacheRead": 0.2,
      "cacheWrite": 2.5
    }
  ],
  "openrouter:openai/gpt-5.6-sol:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 2,
      "output": 7.5,
      "cacheRead": 0.2,
      "cacheWrite": 2.5
    }
  ],
  "openrouter:openai/gpt-5.6-terra": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 5
    }
  ],
  "openrouter:openai/gpt-5.6-terra-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 18,
      "cacheRead": 0.4,
      "cacheWrite": 5
    }
  ],
  "openrouter:openai/gpt-5.6-terra-pro:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 2,
      "output": 9,
      "cacheRead": 0.2,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-5.6-terra:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 2,
      "output": 9,
      "cacheRead": 0.2,
      "cacheWrite": 0
    }
  ],
  "openrouter:openai/gpt-6-astra": [
    {
      "inputTokensAbove": 272000,
      "input": 20,
      "output": 75,
      "cacheRead": 2,
      "cacheWrite": 25
    }
  ],
  "openrouter:openai/gpt-6-astra-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 20,
      "output": 75,
      "cacheRead": 2,
      "cacheWrite": 25
    }
  ],
  "openrouter:openai/gpt-6-astra-pro:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 10,
      "output": 37.5,
      "cacheRead": 1,
      "cacheWrite": 12.5
    }
  ],
  "openrouter:openai/gpt-6-astra:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 10,
      "output": 37.5,
      "cacheRead": 1,
      "cacheWrite": 12.5
    }
  ],
  "openrouter:openai/gpt-6-luna": [
    {
      "inputTokensAbove": 272000,
      "input": 0.2,
      "output": 0.75,
      "cacheRead": 0.02,
      "cacheWrite": 0.25
    }
  ],
  "openrouter:openai/gpt-6-luna-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 0.2,
      "output": 0.75,
      "cacheRead": 0.02,
      "cacheWrite": 0.25
    }
  ],
  "openrouter:openai/gpt-6-luna-pro:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 0.1,
      "output": 0.375,
      "cacheRead": 0.01,
      "cacheWrite": 0.125
    }
  ],
  "openrouter:openai/gpt-6-luna:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 0.1,
      "output": 0.375,
      "cacheRead": 0.01,
      "cacheWrite": 0.125
    }
  ],
  "openrouter:openai/gpt-6-sol": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 15,
      "cacheRead": 0.4,
      "cacheWrite": 5
    }
  ],
  "openrouter:openai/gpt-6-sol-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 15,
      "cacheRead": 0.4,
      "cacheWrite": 5
    }
  ],
  "openrouter:openai/gpt-6-sol-pro:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 2,
      "output": 7.5,
      "cacheRead": 0.2,
      "cacheWrite": 2.5
    }
  ],
  "openrouter:openai/gpt-6-sol:batch": [
    {
      "inputTokensAbove": 272000,
      "input": 2,
      "output": 7.5,
      "cacheRead": 0.2,
      "cacheWrite": 2.5
    }
  ],
  "openrouter:openai/gpt-6.1-sol": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 15,
      "cacheRead": 0.2,
      "cacheWrite": 5
    }
  ],
  "openrouter:openai/gpt-6.1-sol-pro": [
    {
      "inputTokensAbove": 272000,
      "input": 4,
      "output": 15,
      "cacheRead": 0.2,
      "cacheWrite": 5
    }
  ],
  "openrouter:qwen/qwen-plus": [
    {
      "inputTokensAbove": 256000,
      "input": 0.78,
      "output": 2.34,
      "cacheRead": 0.156,
      "cacheWrite": 0.975
    }
  ],
  "openrouter:qwen/qwen-plus-2025-07-28": [
    {
      "inputTokensAbove": 256000,
      "input": 0.78,
      "output": 2.34,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:qwen/qwen3-coder-flash": [
    {
      "inputTokensAbove": 32000,
      "input": 0.325,
      "output": 1.625,
      "cacheRead": 0.065,
      "cacheWrite": 0.40625
    },
    {
      "inputTokensAbove": 128000,
      "input": 0.52,
      "output": 2.6,
      "cacheRead": 0.104,
      "cacheWrite": 0.65
    }
  ],
  "openrouter:qwen/qwen3-coder-plus": [
    {
      "inputTokensAbove": 32000,
      "input": 1.17,
      "output": 5.85,
      "cacheRead": 0.234,
      "cacheWrite": 1.4625
    },
    {
      "inputTokensAbove": 128000,
      "input": 1.95,
      "output": 9.75,
      "cacheRead": 0.39,
      "cacheWrite": 2.4375
    }
  ],
  "openrouter:qwen/qwen3-max": [
    {
      "inputTokensAbove": 32000,
      "input": 1.56,
      "output": 7.8,
      "cacheRead": 0.312,
      "cacheWrite": 1.95
    },
    {
      "inputTokensAbove": 128000,
      "input": 1.95,
      "output": 9.75,
      "cacheRead": 0.39,
      "cacheWrite": 2.4375
    }
  ],
  "openrouter:qwen/qwen3-max-thinking": [
    {
      "inputTokensAbove": 32000,
      "input": 1.56,
      "output": 7.8,
      "cacheRead": 0,
      "cacheWrite": 0
    },
    {
      "inputTokensAbove": 128000,
      "input": 1.95,
      "output": 9.75,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:qwen/qwen3.5-plus-02-15": [
    {
      "inputTokensAbove": 256000,
      "input": 0.325,
      "output": 1.95,
      "cacheRead": 0,
      "cacheWrite": 0
    }
  ],
  "openrouter:qwen/qwen3.5-plus-20260420": [
    {
      "inputTokensAbove": 256000,
      "input": 0.375,
      "output": 2.25,
      "cacheRead": 0,
      "cacheWrite": 0.46875
    }
  ],
  "openrouter:qwen/qwen3.6-flash": [
    {
      "inputTokensAbove": 256000,
      "input": 0.75,
      "output": 3,
      "cacheRead": 0,
      "cacheWrite": 0.9375
    }
  ],
  "openrouter:qwen/qwen3.6-max-preview": [
    {
      "inputTokensAbove": 128000,
      "input": 1.58,
      "output": 9.48,
      "cacheRead": 0,
      "cacheWrite": 1.975
    }
  ],
  "openrouter:qwen/qwen3.6-plus": [
    {
      "inputTokensAbove": 256000,
      "input": 1.3,
      "output": 3.9,
      "cacheRead": 0,
      "cacheWrite": 1.625
    }
  ],
  "openrouter:qwen/qwen3.7-flash": [
    {
      "inputTokensAbove": 32000,
      "input": 0.1,
      "output": 0.4,
      "cacheRead": 0.02,
      "cacheWrite": 0.125
    },
    {
      "inputTokensAbove": 256000,
      "input": 0.2,
      "output": 0.8,
      "cacheRead": 0.04,
      "cacheWrite": 0.25
    }
  ],
  "openrouter:qwen/qwen3.7-plus": [
    {
      "inputTokensAbove": 256000,
      "input": 0.96,
      "output": 3.84,
      "cacheRead": 0.192,
      "cacheWrite": 1.2
    }
  ],
  "openrouter:sakana/fugu-ultra": [
    {
      "inputTokensAbove": 272000,
      "input": 10,
      "output": 45,
      "cacheRead": 1,
      "cacheWrite": 0
    }
  ],
  "openrouter:sakana/fugu-ultra-v2": [
    {
      "inputTokensAbove": 272000,
      "input": 10,
      "output": 45,
      "cacheRead": 1,
      "cacheWrite": 0
    }
  ],
  "openrouter:x-ai/grok-4.20": [
    {
      "inputTokensAbove": 200000,
      "input": 2.5,
      "output": 5,
      "cacheRead": 0.4,
      "cacheWrite": 0
    }
  ],
  "openrouter:x-ai/grok-4.3": [
    {
      "inputTokensAbove": 200000,
      "input": 2.5,
      "output": 5,
      "cacheRead": 0.4,
      "cacheWrite": 0
    }
  ],
  "openrouter:x-ai/grok-4.3:batch": [
    {
      "inputTokensAbove": 200000,
      "input": 2,
      "output": 4,
      "cacheRead": 0.32,
      "cacheWrite": 0
    }
  ],
  "openrouter:x-ai/grok-4.5": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 12,
      "cacheRead": 0.6,
      "cacheWrite": 0
    }
  ],
  "openrouter:x-ai/grok-4.6": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 12,
      "cacheRead": 1,
      "cacheWrite": 0
    }
  ],
  "openrouter:x-ai/grok-4.7": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 12,
      "cacheRead": 1,
      "cacheWrite": 0
    }
  ],
  "openrouter:x-ai/grok-build-0.1": [
    {
      "inputTokensAbove": 200000,
      "input": 2,
      "output": 4,
      "cacheRead": 0.4,
      "cacheWrite": 0
    }
  ],
  "xai:grok-4.3": [
    {
      "inputTokensAbove": 200000,
      "input": 2.5,
      "output": 5,
      "cacheRead": 0.4,
      "cacheWrite": 0
    }
  ],
  "xai:grok-4.5": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 12,
      "cacheRead": 0.6,
      "cacheWrite": 0
    }
  ],
  "xai:grok-4.6": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 12,
      "cacheRead": 1,
      "cacheWrite": 0
    }
  ],
  "xai:grok-4.7": [
    {
      "inputTokensAbove": 200000,
      "input": 4,
      "output": 12,
      "cacheRead": 1,
      "cacheWrite": 0
    }
  ]
};

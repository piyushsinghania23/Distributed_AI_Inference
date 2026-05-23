import { Logger, registerWorker } from "iii-sdk";
import { randomUUID } from "node:crypto";

type InferPayload = {
  prompt: string;
  max_new_tokens?: number;
  temperature?: number;
  request_id?: string;
};

type ModelResult = {
  request_id: string;
  model_id: string;
  prompt: string;
  completion: string;
  generated_text: string;
  latency_ms: number;
  max_new_tokens: number;
  temperature: number;
};

const iiiUrl = process.env.III_URL ?? "ws://127.0.0.1:49134";
const workerName = process.env.CALLER_WORKER_NAME ?? "caller-worker";
const logger = new Logger(workerName);

const iii = registerWorker(iiiUrl);

const formatError = (err: unknown): string => {
  if (err instanceof Error) {
    return `${err.name}: ${err.message}`;
  }
  try {
    return JSON.stringify(err);
  } catch {
    return String(err);
  }
};

iii.registerFunction(
  {
    id: "inference::generate",
  },
  async (payload: InferPayload) => {
    const prompt = (payload?.prompt ?? "").trim();
    if (!prompt) {
      throw new Error("prompt is required");
    }

    const max_new_tokens = payload.max_new_tokens ?? 32;
    const temperature = payload.temperature ?? 0.35;
    const request_id = payload.request_id ?? randomUUID();

    let modelResult: ModelResult;
    try {
      modelResult = (await iii.trigger({
        function_id: "model::infer",
        payload: {
          prompt,
          max_new_tokens,
          temperature,
          request_id,
        },
        timeoutMs: 180_000,
      })) as ModelResult;
    } catch (err) {
      const detail = formatError(err);
      logger.error(`model::infer failed: ${detail}`);
      throw new Error(`model::infer failed: ${detail}`);
    }

    try {
      await iii.trigger({
        function_id: "state::append_history",
        payload: {
          request_id,
          prompt,
          completion: modelResult.completion,
          generated_text: modelResult.generated_text,
          model_id: modelResult.model_id,
          model_latency_ms: modelResult.latency_ms,
          created_at: new Date().toISOString(),
        },
      });
    } catch (err) {
      logger.error(`state::append_history failed: ${formatError(err)}`);
    }

    return {
      request_id,
      prompt,
      completion: modelResult.completion,
      generated_text: modelResult.generated_text,
      model_id: modelResult.model_id,
      model_latency_ms: modelResult.latency_ms,
    };
  },
);

logger.info(`Connected caller-worker to ${iiiUrl}`);
logger.info("Registered function inference::generate");
await new Promise(() => undefined);

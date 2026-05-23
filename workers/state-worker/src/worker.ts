import fs from "node:fs";
import path from "node:path";
import { Logger, registerWorker } from "iii-sdk";

type HistoryItem = {
  request_id: string;
  prompt: string;
  completion: string;
  generated_text: string;
  model_id: string;
  model_latency_ms: number;
  created_at: string;
};

const iiiUrl = process.env.III_URL ?? "ws://127.0.0.1:49134";
const workerName = process.env.STATE_WORKER_NAME ?? "state-worker";
const defaultHistoryPath =
  process.platform === "win32"
    ? "C:\\tmp\\distributed-ai-history.json"
    : "/tmp/distributed-ai-history.json";
const historyPath = process.env.HISTORY_PATH ?? defaultHistoryPath;
const logger = new Logger(workerName);

const iii = registerWorker(iiiUrl);

const ensureStore = () => {
  const dir = path.dirname(historyPath);
  fs.mkdirSync(dir, { recursive: true });
  if (!fs.existsSync(historyPath)) {
    fs.writeFileSync(historyPath, "[]", "utf8");
  }
};

const loadHistory = (): HistoryItem[] => {
  ensureStore();
  try {
    const raw = fs.readFileSync(historyPath, "utf8");
    const parsed = JSON.parse(raw) as HistoryItem[];
    return Array.isArray(parsed) ? parsed : [];
  } catch {
    return [];
  }
};

const saveHistory = (items: HistoryItem[]) => {
  ensureStore();
  fs.writeFileSync(historyPath, JSON.stringify(items, null, 2), "utf8");
};

iii.registerFunction(
  {
    id: "state::append_history",
  },
  async (payload: HistoryItem) => {
    const items = loadHistory();
    items.unshift(payload);
    const trimmed = items.slice(0, 500);
    saveHistory(trimmed);
    return {
      ok: true,
      count: trimmed.length,
    };
  },
);

iii.registerFunction(
  {
    id: "state::get_history",
  },
  async (payload: { limit?: number } | undefined) => {
    const requestedLimit = Number(payload?.limit ?? 20);
    const safeLimit = Number.isFinite(requestedLimit)
      ? Math.min(Math.max(requestedLimit, 1), 100)
      : 20;

    const items = loadHistory();
    return {
      items: items.slice(0, safeLimit),
      count: items.length,
    };
  },
);

logger.info(`Connected state-worker to ${iiiUrl}`);
logger.info("Registered state::append_history and state::get_history");
await new Promise(() => undefined);

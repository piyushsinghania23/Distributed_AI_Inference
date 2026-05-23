import os
from pathlib import Path
from typing import Any, Dict

from fastapi import FastAPI, HTTPException, Query
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field

try:
    from iii import Logger, register_worker
except ImportError as exc:
    raise RuntimeError("Unable to import iii SDK. Install requirements first.") from exc


III_URL = os.getenv("III_URL", "ws://127.0.0.1:49134")
WORKER_NAME = os.getenv("API_WORKER_NAME", "api-gateway")
BASE_DIR = Path(__file__).resolve().parent
STATIC_DIR = BASE_DIR / "static"
INDEX_HTML = STATIC_DIR / "index.html"

logger = Logger("api-gateway")
rpc_worker = register_worker(III_URL)


class InferRequest(BaseModel):
    prompt: str = Field(min_length=1, max_length=2000)
    max_new_tokens: int = Field(default=32, ge=1, le=128)
    temperature: float = Field(default=0.35, ge=0.1, le=2.0)


class InferResponse(BaseModel):
    request_id: str
    prompt: str
    completion: str
    generated_text: str
    model_id: str
    model_latency_ms: float


def _trigger(function_id: str, payload: Dict[str, Any], timeout_ms: int | None = None) -> Any:
    try:
        request: Dict[str, Any] = {
            "function_id": function_id,
            "payload": payload,
        }
        if timeout_ms is not None:
            request["timeout_ms"] = timeout_ms
        return rpc_worker.trigger(request)
    except Exception as exc:
        details = f"{exc.__class__.__name__}: {exc!s}".strip()
        logger.error(f"RPC trigger failed for {function_id}: {details}")
        if "function_not_found" in details:
            raise HTTPException(
                status_code=503,
                detail=f"Worker function not ready yet ({function_id}). Please retry in a few seconds.",
            ) from exc
        raise HTTPException(status_code=502, detail=f"RPC call failed: {details}") from exc


app = FastAPI(
    title="Distributed AI Inference API",
    version="1.0.0",
)


@app.get("/")
def index() -> FileResponse:
    if not INDEX_HTML.exists():
        raise HTTPException(status_code=500, detail="Frontend file not found")
    return FileResponse(INDEX_HTML)


@app.get("/health")
def health() -> Dict[str, Any]:
    return {"ok": True, "engine_url": III_URL}


@app.post("/v1/infer", response_model=InferResponse)
def infer(body: InferRequest) -> Dict[str, Any]:
    result = _trigger(
        "inference::generate",
        {
            "prompt": body.prompt,
            "max_new_tokens": body.max_new_tokens,
            "temperature": body.temperature,
        },
        timeout_ms=240_000,
    )

    if not isinstance(result, dict):
        raise HTTPException(status_code=502, detail="Unexpected worker response format")
    return result


@app.get("/v1/history")
def history(limit: int = Query(default=20, ge=1, le=100)) -> Dict[str, Any]:
    result = _trigger("state::get_history", {"limit": limit})
    if not isinstance(result, dict):
        raise HTTPException(status_code=502, detail="Unexpected worker response format")
    return result

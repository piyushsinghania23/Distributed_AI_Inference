import os
import socket
import time
import uuid
from typing import Any, Dict, Optional

import torch
from transformers import AutoModelForCausalLM, AutoTokenizer

try:
    from iii import Logger, register_worker
except ImportError as exc:
    raise RuntimeError(
        "Unable to import iii SDK. Ensure requirements are installed."
    ) from exc


MODEL_ID = os.getenv("MODEL_ID", "distilgpt2")
FALLBACK_MODEL_ID = os.getenv("MODEL_FALLBACK_ID", "sshleifer/tiny-gpt2")
MAX_CONTEXT = int(os.getenv("MODEL_MAX_CONTEXT", "256"))
III_URL = os.getenv("III_URL", "ws://127.0.0.1:49134")
PRELOAD_ON_STARTUP = os.getenv("MODEL_PRELOAD_ON_STARTUP", "0") == "1"

logger = Logger("model-worker")

_tokenizer: Optional[AutoTokenizer] = None
_model: Optional[AutoModelForCausalLM] = None
_loaded_model_id: Optional[str] = None


def _is_offline_mode() -> bool:
    return (
        os.getenv("MODEL_LOCAL_FILES_ONLY", "0") == "1"
        or os.getenv("HF_HUB_OFFLINE", "0") == "1"
        or os.getenv("TRANSFORMERS_OFFLINE", "0") == "1"
    )


def _can_reach_huggingface(timeout_sec: float = 1.5) -> bool:
    try:
        with socket.create_connection(("huggingface.co", 443), timeout=timeout_sec):
            return True
    except OSError:
        return False


def _load_model() -> None:
    global _tokenizer, _model, _loaded_model_id
    if _tokenizer is not None and _model is not None:
        return

    local_only = _is_offline_mode()
    network_reachable = False if local_only else _can_reach_huggingface()
    if not local_only and not network_reachable:
        logger.info(
            "huggingface.co is unreachable from this environment; using local cache fallback."
        )
    candidate_models = []
    for candidate in (MODEL_ID, FALLBACK_MODEL_ID):
        normalized = str(candidate or "").strip()
        if normalized and normalized not in candidate_models:
            candidate_models.append(normalized)

    if not candidate_models:
        raise RuntimeError("No model candidates configured")

    load_errors = []
    for idx, candidate in enumerate(candidate_models):
        candidate_local_only = local_only or idx > 0 or (idx == 0 and not network_reachable)
        try:
            logger.info(
                f"Loading model: {candidate} (local_files_only={candidate_local_only})"
            )
            tokenizer = AutoTokenizer.from_pretrained(
                candidate, local_files_only=candidate_local_only
            )
            model = AutoModelForCausalLM.from_pretrained(
                candidate, local_files_only=candidate_local_only
            )
            model.eval()

            if tokenizer.pad_token is None and tokenizer.eos_token is not None:
                tokenizer.pad_token = tokenizer.eos_token

            _tokenizer = tokenizer
            _model = model
            _loaded_model_id = candidate
            logger.info(f"Model loaded: {_loaded_model_id}")
            return
        except Exception as exc:
            detail = f"{exc.__class__.__name__}: {exc!s}".strip()
            logger.error(f"Model load failed for {candidate}: {detail}")
            load_errors.append(f"{candidate} -> {detail}")

    raise RuntimeError(
        "Unable to load any configured model. Tried: " + "; ".join(load_errors)
    )


def infer(payload: Dict[str, Any], *_args: Any, **_kwargs: Any) -> Dict[str, Any]:
    _load_model()

    assert _tokenizer is not None
    assert _model is not None

    prompt = str(payload.get("prompt", "")).strip()
    if not prompt:
        raise ValueError("prompt is required")

    max_new_tokens = int(payload.get("max_new_tokens", 48))
    max_new_tokens = max(1, min(max_new_tokens, 128))

    temperature = float(payload.get("temperature", 0.35))
    temperature = min(max(temperature, 0.1), 2.0)
    top_p = float(payload.get("top_p", 0.9))
    top_p = min(max(top_p, 0.1), 1.0)
    repetition_penalty = float(payload.get("repetition_penalty", 1.15))
    repetition_penalty = min(max(repetition_penalty, 1.0), 2.0)
    no_repeat_ngram_size = int(payload.get("no_repeat_ngram_size", 3))
    no_repeat_ngram_size = max(0, min(no_repeat_ngram_size, 8))

    request_id = str(payload.get("request_id", uuid.uuid4()))
    t0 = time.time()

    encoded = _tokenizer(
        prompt,
        return_tensors="pt",
        truncation=True,
        max_length=MAX_CONTEXT,
    )

    do_sample = temperature >= 0.2
    generate_kwargs: Dict[str, Any] = {
        **encoded,
        "max_new_tokens": max_new_tokens,
        "pad_token_id": _tokenizer.pad_token_id,
        "eos_token_id": _tokenizer.eos_token_id,
        "repetition_penalty": repetition_penalty,
        "no_repeat_ngram_size": no_repeat_ngram_size,
    }
    if do_sample:
        generate_kwargs.update(
            {
                "do_sample": True,
                "temperature": temperature,
                "top_p": top_p,
                "top_k": 50,
            }
        )
    else:
        generate_kwargs.update({"do_sample": False})

    with torch.inference_mode():
        output_ids = _model.generate(**generate_kwargs)

    generated = _tokenizer.decode(output_ids[0], skip_special_tokens=True)
    completion = generated[len(prompt) :].strip() if generated.startswith(prompt) else generated

    elapsed_ms = round((time.time() - t0) * 1000, 2)

    return {
        "request_id": request_id,
        "model_id": _loaded_model_id or MODEL_ID,
        "prompt": prompt,
        "completion": completion,
        "generated_text": generated,
        "latency_ms": elapsed_ms,
        "max_new_tokens": max_new_tokens,
        "temperature": temperature,
    }


def main() -> None:
    os.environ.setdefault("HF_HUB_OFFLINE", "0")
    os.environ.setdefault("TRANSFORMERS_OFFLINE", "0")
    logger.info(f"Connecting model-worker to {III_URL}")

    worker = register_worker(III_URL)
    worker.register_function("model::infer", infer)

    logger.info("model::infer registered")
    if PRELOAD_ON_STARTUP:
        try:
            _load_model()
        except Exception as exc:
            logger.error(f"Model preload failed: {exc.__class__.__name__}: {exc}")
    while True:
        time.sleep(60)


if __name__ == "__main__":
    main()

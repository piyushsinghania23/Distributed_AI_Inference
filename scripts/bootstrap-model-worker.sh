#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

require_root

REPO_URL="${1:?repo_url required}"
REPO_REF="${2:-main}"
ENGINE_URL="${3:?engine_url required}"

log "Bootstrapping model-worker VM"
install_base_packages
sync_repo "${REPO_URL}" "${REPO_REF}"

SERVICE_DIR="${APP_DIR}/workers/model-worker"
ensure_python_venv "${SERVICE_DIR}"
"${SERVICE_DIR}/.venv/bin/pip" install -r "${SERVICE_DIR}/requirements.txt"
chown -R "${SERVICE_USER}:${SERVICE_USER}" "${SERVICE_DIR}"

write_env_file "/etc/distributed-ai/model-worker.env" \
  "III_URL=${ENGINE_URL}" \
  "MODEL_ID=distilgpt2" \
  "MODEL_FALLBACK_ID=sshleifer/tiny-gpt2" \
  "HF_HUB_OFFLINE=0" \
  "TRANSFORMERS_OFFLINE=0" \
  "MODEL_MAX_CONTEXT=256"

install_service "${APP_DIR}/systemd/model-worker.service" "model-worker.service"
log "Model worker bootstrap complete"

#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

require_root

REPO_URL="${1:?repo_url required}"
REPO_REF="${2:-main}"
ENGINE_URL="${3:?engine_url required}"
API_PORT="${4:-8080}"

log "Bootstrapping API gateway VM"
install_base_packages
sync_repo "${REPO_URL}" "${REPO_REF}"

SERVICE_DIR="${APP_DIR}/api-gateway"
ensure_python_venv "${SERVICE_DIR}"
"${SERVICE_DIR}/.venv/bin/pip" install -r "${SERVICE_DIR}/requirements.txt"
chown -R "${SERVICE_USER}:${SERVICE_USER}" "${SERVICE_DIR}"

write_env_file "/etc/distributed-ai/api-gateway.env" \
  "III_URL=${ENGINE_URL}" \
  "API_WORKER_NAME=api-gateway" \
  "API_PORT=${API_PORT}"

install_service "${APP_DIR}/systemd/api-gateway.service" "api-gateway.service"
log "API gateway bootstrap complete"

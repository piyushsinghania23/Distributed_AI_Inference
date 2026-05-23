#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

require_root

REPO_URL="${1:?repo_url required}"
REPO_REF="${2:-main}"
ENGINE_URL="${3:?engine_url required}"

log "Bootstrapping state-worker VM"
install_base_packages
install_nodejs
sync_repo "${REPO_URL}" "${REPO_REF}"

SERVICE_DIR="${APP_DIR}/workers/state-worker"
cd "${SERVICE_DIR}"
npm install
chown -R "${SERVICE_USER}:${SERVICE_USER}" "${SERVICE_DIR}"
install -d /var/lib/distributed-ai-state
chown -R "${SERVICE_USER}:${SERVICE_USER}" /var/lib/distributed-ai-state

write_env_file "/etc/distributed-ai/state-worker.env" \
  "III_URL=${ENGINE_URL}" \
  "STATE_WORKER_NAME=state-worker" \
  "HISTORY_PATH=/var/lib/distributed-ai-state/history.json"

install_service "${APP_DIR}/systemd/state-worker.service" "state-worker.service"
log "State worker bootstrap complete"

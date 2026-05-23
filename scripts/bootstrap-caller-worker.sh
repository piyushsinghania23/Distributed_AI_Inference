#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

require_root

REPO_URL="${1:?repo_url required}"
REPO_REF="${2:-main}"
ENGINE_URL="${3:?engine_url required}"

log "Bootstrapping caller-worker VM"
install_base_packages
install_nodejs
sync_repo "${REPO_URL}" "${REPO_REF}"

SERVICE_DIR="${APP_DIR}/workers/caller-worker"
cd "${SERVICE_DIR}"
npm install
chown -R "${SERVICE_USER}:${SERVICE_USER}" "${SERVICE_DIR}"

write_env_file "/etc/distributed-ai/caller-worker.env" \
  "III_URL=${ENGINE_URL}" \
  "CALLER_WORKER_NAME=caller-worker"

install_service "${APP_DIR}/systemd/caller-worker.service" "caller-worker.service"
log "Caller worker bootstrap complete"

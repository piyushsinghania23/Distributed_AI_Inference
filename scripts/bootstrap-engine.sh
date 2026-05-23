#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

require_root

REPO_URL="${1:?repo_url required}"
REPO_REF="${2:-main}"

log "Bootstrapping engine VM"
install_base_packages
install_docker
sync_repo "${REPO_URL}" "${REPO_REF}"

install_service "${APP_DIR}/systemd/iii-engine.service" "iii-engine.service"
log "Engine bootstrap complete"

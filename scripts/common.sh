#!/usr/bin/env bash
set -euo pipefail

APP_DIR="/opt/distributed-ai"
SERVICE_USER="ubuntu"

log() {
  echo "[bootstrap] $*"
}

require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "This script must run as root." >&2
    exit 1
  fi
}

sync_repo() {
  local repo_url="$1"
  local repo_ref="$2"

  if [[ ! -d "${APP_DIR}/.git" ]]; then
    log "Cloning repository ${repo_url} into ${APP_DIR}"
    git clone "${repo_url}" "${APP_DIR}"
  fi

  cd "${APP_DIR}"
  git fetch --all --tags || true
  git checkout "${repo_ref}" || true
  git pull --ff-only origin "${repo_ref}" || true
  chmod +x scripts/*.sh || true
}

install_base_packages() {
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -y
  apt-get install -y git curl ca-certificates build-essential python3 python3-venv python3-pip
}

install_nodejs() {
  if command -v node >/dev/null 2>&1; then
    return
  fi
  curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
  apt-get install -y nodejs
}

install_docker() {
  if command -v docker >/dev/null 2>&1; then
    return
  fi

  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu \
    $(. /etc/os-release && echo "${VERSION_CODENAME}") stable" \
    | tee /etc/apt/sources.list.d/docker.list >/dev/null
  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
}

ensure_python_venv() {
  local service_dir="$1"
  python3 -m venv "${service_dir}/.venv"
  "${service_dir}/.venv/bin/pip" install --upgrade pip
}

write_env_file() {
  local path="$1"
  shift
  install -d "$(dirname "${path}")"
  : >"${path}"
  while [[ "$#" -gt 0 ]]; do
    echo "$1" >>"${path}"
    shift
  done
}

install_service() {
  local unit_source="$1"
  local unit_name="$2"

  cp "${unit_source}" "/etc/systemd/system/${unit_name}"
  systemctl daemon-reload
  systemctl enable --now "${unit_name}"
}

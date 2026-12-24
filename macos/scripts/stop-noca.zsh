#!/usr/bin/env zsh
set -euo pipefail

export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export DOCKER_HOST="unix://$HOME/.colima/default/docker.sock"

pkill -f "uvicorn app.main:app" >/dev/null 2>&1 || true

if [[ "${1:-}" == "--all" ]]; then
  if command -v colima >/dev/null 2>&1; then
    colima stop >/dev/null 2>&1 || true
  fi
fi

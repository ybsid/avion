#!/usr/bin/env zsh
set -euo pipefail

export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export DOCKER_HOST="unix://$HOME/.colima/default/docker.sock"

REBIND=0
if [[ "${1:-}" == "--rebind" ]]; then
  REBIND=1
fi

detect_lan_ip() {
  local ip=""
  ip="$(ipconfig getifaddr en0 2>/dev/null || true)"
  if [[ -z "$ip" ]]; then
    ip="$(ipconfig getifaddr en1 2>/dev/null || true)"
  fi
  echo "$ip"
}

load_key() {
  local service="$1"
  /usr/bin/security find-generic-password -s "$service" -w 2>/dev/null || true
}

export NVIDIA_API_KEY="$(load_key noca-nvidia-api-key)"
export GEMINI_API_KEY="$(load_key noca-gemini-api-key)"

if ! command -v colima >/dev/null 2>&1; then
  echo "colima not installed"
  exit 1
fi

if ! colima status >/dev/null 2>&1; then
  colima start --cpu 4 --memory 4
fi

if ! command -v noca >/dev/null 2>&1; then
  echo "noca CLI not found at ~/.local/bin/noca"
  exit 1
fi

LAN_IP="$(detect_lan_ip)"
if [[ -n "$LAN_IP" && "$REBIND" -eq 1 ]]; then
  noca vm add local --name macbook --host "$LAN_IP" || true
fi

noca router probe mac-agent >/dev/null 2>&1 || true

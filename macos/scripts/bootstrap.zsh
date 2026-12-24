#!/usr/bin/env zsh
set -euo pipefail

export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export DOCKER_HOST="unix://$HOME/.colima/default/docker.sock"

APP_SUPPORT="$HOME/Library/Application Support/Avion"
LOGS_DIR="$HOME/Library/Logs/Avion"
BACKEND_VENV="$APP_SUPPORT/backend-venv"
KOKORO_VENV="$APP_SUPPORT/kokoro-venv"
KOKORO_DIR="$APP_SUPPORT/kokoro"
NOCA_DIR="$HOME/.noca"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BACKEND_SRC="${AVION_BACKEND_SRC:-$(cd "$SCRIPT_DIR/../backend" 2>/dev/null && pwd || echo "$HOME/avion/backend")}"
SKIP_KOKORO="${SKIP_KOKORO:-0}"
SKIP_NOCA="${SKIP_NOCA:-0}"

mkdir -p "$APP_SUPPORT" "$LOGS_DIR" "$HOME/.local/bin" "$NOCA_DIR"

step() {
  echo "STEP:$1:$2${3:+:$3}"
}

detect_lan_ip() {
  local ip=""
  ip="$(ipconfig getifaddr en0 2>/dev/null || true)"
  if [[ -z "$ip" ]]; then
    ip="$(ipconfig getifaddr en1 2>/dev/null || true)"
  fi
  echo "$ip"
}

save_keychain() {
  local service="$1"
  local value="$2"
  /usr/bin/security add-generic-password -U -a "$USER" -s "$service" -w "$value" >/dev/null
}

load_keychain() {
  local service="$1"
  /usr/bin/security find-generic-password -s "$service" -w 2>/dev/null || true
}

step keychain running
if [[ -n "${GEMINI_API_KEY:-}" ]]; then
  save_keychain "noca-gemini-api-key" "$GEMINI_API_KEY"
fi
if [[ -n "${NVIDIA_API_KEY:-}" ]]; then
  save_keychain "noca-nvidia-api-key" "$NVIDIA_API_KEY"
fi
export GEMINI_API_KEY="$(load_keychain noca-gemini-api-key)"
export NVIDIA_API_KEY="$(load_keychain noca-nvidia-api-key)"
if [[ -z "$GEMINI_API_KEY" && -z "$NVIDIA_API_KEY" ]]; then
  step keychain error "No API keys provided or found in Keychain."
  exit 1
fi
step keychain done

step homebrew running
if command -v brew >/dev/null 2>&1; then
  step homebrew skipped "Already installed"
else
  step homebrew error "Homebrew is required. Install from https://brew.sh and re-run setup."
  exit 1
fi

step core_deps running
MISSING_FORMULAE=()
command -v python3.12 >/dev/null 2>&1 || MISSING_FORMULAE+=("python@3.12")
if [[ "$SKIP_NOCA" != "1" ]]; then
  command -v colima >/dev/null 2>&1 || MISSING_FORMULAE+=("colima")
  command -v docker >/dev/null 2>&1 || MISSING_FORMULAE+=("docker")
fi
if [[ "${#MISSING_FORMULAE[@]}" -eq 0 ]]; then
  step core_deps skipped "Already installed"
else
  brew install "${MISSING_FORMULAE[@]}"
  step core_deps done
fi

PY312="$(command -v python3.12 || brew --prefix python@3.12)/bin/python3.12"
if [[ ! -x "$PY312" ]]; then
  PY312="$(command -v python3.12)"
fi

step backend_venv running
if [[ ! -x "$BACKEND_VENV/bin/uvicorn" ]]; then
  "$PY312" -m venv "$BACKEND_VENV"
fi
"$BACKEND_VENV/bin/pip" install --quiet --upgrade pip
"$BACKEND_VENV/bin/pip" install --quiet -r "$BACKEND_SRC/requirements.txt"
step backend_venv done

if [[ "$SKIP_KOKORO" == "1" ]]; then
  step kokoro skipped "Disabled by user"
else
  step kokoro running
  mkdir -p "$KOKORO_DIR"
  if [[ ! -x "$KOKORO_VENV/bin/python" ]]; then
    "$PY312" -m venv "$KOKORO_VENV"
  fi
  "$KOKORO_VENV/bin/pip" install --quiet -U kokoro-onnx numpy
  if [[ ! -s "$KOKORO_DIR/kokoro-v1.0.onnx" ]]; then
    curl -L --fail --silent --show-error \
      -o "$KOKORO_DIR/kokoro-v1.0.onnx" \
      "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx"
  fi
  if [[ ! -s "$KOKORO_DIR/voices-v1.0.bin" ]]; then
    curl -L --fail --silent --show-error \
      -o "$KOKORO_DIR/voices-v1.0.bin" \
      "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin"
  fi
  step kokoro done
fi

if [[ "$SKIP_NOCA" == "1" ]]; then
  step noca_cli skipped "Disabled by user"
  step noca_stack skipped "Disabled by user"
else
  step noca_cli running
  if command -v noca >/dev/null 2>&1; then
    step noca_cli skipped "Already installed"
  else
    if ! command -v git >/dev/null 2>&1; then
      brew install git
    fi
    if ! command -v go >/dev/null 2>&1; then
      brew install go
    fi
    TMP_NOCA="$(mktemp -d)"
    trap 'rm -rf "$TMP_NOCA"' EXIT
    git clone --depth 1 https://github.com/NVIDIA/NOCA.git "$TMP_NOCA/NOCA"
    (cd "$TMP_NOCA/NOCA" && go build -o "$HOME/.local/bin/noca" ./cmd/noca)
    chmod +x "$HOME/.local/bin/noca"
    step noca_cli done
  fi

  step noca_stack running
  if ! colima status >/dev/null 2>&1; then
    colima start --cpu 4 --memory 4
  fi

  if [[ ! -s "$NOCA_DIR/router.yaml" ]]; then
    cat << 'YAML' > "$NOCA_DIR/router.yaml"
listen: 127.0.0.1:8090
providers:
  nvidia-prod:
    type: nvidia
    base_url: https://integrate.api.nvidia.com
    api_key_env: NVIDIA_API_KEY
  gemini:
    type: openai
    base_url: https://generativelanguage.googleapis.com/v1beta/openai
    api_key_env: GEMINI_API_KEY
routes:
  noca/general:
    provider: nvidia-prod
    model: nvidia/nemotron-3.5-super-vl-120b-a12b
    mode: chat
    timeout: 600
  noca/planning:
    provider: nvidia-prod
    model: nvidia/nemotron-3.5-lightning-30b-a3b
    mode: chat
    timeout: 600
  noca/vision:
    provider: gemini
    model: gemini-flash-lite-latest
    mode: chat
YAML
  fi

  LAN_IP="$(detect_lan_ip)"
  if [[ -n "$LAN_IP" ]]; then
    noca vm add local --name macbook --host "$LAN_IP" || true
  fi
  noca router probe mac-agent >/dev/null 2>&1 || true
  step noca_stack done
fi

step health_check running
echo "AVION_BOOTSTRAP_COMPLETE"
step health_check done

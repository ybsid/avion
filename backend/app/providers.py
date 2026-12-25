from __future__ import annotations

import json
import os
import subprocess
import threading
import urllib.error
import urllib.request
from typing import Any

GEMINI_OPENAI_URL = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
DEFAULT_GEMINI_VISION_MODEL = os.environ.get("AVION_VISION_MODEL", "gemini-flash-lite-latest")
ROUTER_URL = os.environ.get("NOCA_ROUTER_URL", "http://127.0.0.1:8090/v1/chat/completions")

_gemini_key_cache: str | None = None
_http_lock = threading.Lock()
_http_client: Any = None


def get_gemini_api_key() -> str | None:
    global _gemini_key_cache
    env_key = os.environ.get("GEMINI_API_KEY", "").strip()
    if env_key:
        return env_key
    if _gemini_key_cache:
        return _gemini_key_cache
    try:
        res = subprocess.run(
            ["/usr/bin/security", "find-generic-password", "-s", "noca-gemini-api-key", "-w"],
            capture_output=True,
            text=True,
            timeout=3.0,
        )
        if res.returncode == 0:
            key = res.stdout.strip()
            if key:
                _gemini_key_cache = key
                return key
    except Exception:
        pass
    return None


def _get_http_client() -> Any:
    global _http_client
    if _http_client is not None:
        return _http_client
    with _http_lock:
        if _http_client is not None:
            return _http_client
        try:
            import httpx  # type: ignore

            _http_client = httpx.Client(timeout=45.0)
        except Exception:
            _http_client = False
    return _http_client


def _post_json(
    url: str,
    payload: dict[str, Any],
    headers: dict[str, str] | None = None,
    timeout: float = 45.0,
) -> dict[str, Any]:
    req_headers = {"Content-Type": "application/json"}
    if headers:
        req_headers.update(headers)

    client = _get_http_client()
    if client:
        resp = client.post(url, json=payload, headers=req_headers, timeout=timeout)
        if resp.status_code >= 400:
            raise RuntimeError(f"HTTP {resp.status_code}: {resp.text[:500]}")
        return resp.json()

    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers=req_headers,
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"HTTP {exc.code}: {body[:500]}") from exc


def call_vision(
    payload: dict[str, Any],
    timeout: float = 45.0,
    prefer_direct: bool = True,
) -> tuple[dict[str, Any], str]:
    """Call Gemini Flash Lite directly when a Keychain/env key is present, falling back to NOCA router."""
    errors: list[str] = []

    if prefer_direct:
        api_key = get_gemini_api_key()
        if api_key:
            direct_payload = dict(payload)
            req_model = str(direct_payload.get("model") or "")
            if not req_model or req_model.startswith("noca/"):
                direct_payload["model"] = DEFAULT_GEMINI_VISION_MODEL
            try:
                data = _post_json(
                    GEMINI_OPENAI_URL,
                    direct_payload,
                    headers={"Authorization": f"Bearer {api_key}"},
                    timeout=timeout,
                )
                return data, "gemini-direct"
            except Exception as exc:
                errors.append(f"gemini-direct: {exc}")

    try:
        data = _post_json(ROUTER_URL, payload, timeout=timeout)
        return data, "noca-router"
    except Exception as exc:
        errors.append(f"noca-router: {exc}")

    raise RuntimeError("Vision request failed (" + " | ".join(errors) + ")")

from __future__ import annotations

import base64
import io
import json
import os
import re
import struct
import subprocess
import threading
import urllib.error
import urllib.request
import wave
from pathlib import Path
from typing import Any

GEMINI_TTS_URL = "https://generativelanguage.googleapis.com/v1beta/interactions"
DEFAULT_GEMINI_MODEL = "gemini-3.8-flash-lite-tts"
DEFAULT_GEMINI_VOICE = "Kore"
DEFAULT_GEMINI_STYLE = "clear, calm, natural, and concise assistant voice"

APP_SUPPORT_DIR = Path(
    os.environ.get(
        "AVION_DATA_DIR",
        str(Path.home() / "Library" / "Application Support" / "Avion"),
    )
)
LEGACY_SHARE_DIR = Path.home() / ".local" / "share" / "avion"


def _pick_existing_path(preferred: Path, legacy: Path) -> Path:
    if preferred.exists():
        return preferred
    if legacy.exists():
        return legacy
    return preferred


KOKORO_DIR = _pick_existing_path(APP_SUPPORT_DIR / "kokoro", LEGACY_SHARE_DIR / "kokoro")
KOKORO_MODEL_PATH = KOKORO_DIR / "kokoro-v1.0.onnx"
KOKORO_VOICES_PATH = KOKORO_DIR / "voices-v1.0.bin"
KOKORO_VENV_PYTHON = _pick_existing_path(
    APP_SUPPORT_DIR / "kokoro-venv" / "bin" / "python",
    LEGACY_SHARE_DIR / "kokoro-venv" / "bin" / "python",
)
DEFAULT_KOKORO_VOICE = "af_heart"

_gemini_key_cache: str | None = None
_http_lock = threading.Lock()
_http_client: Any = None
_kokoro_lock = threading.Lock()
_kokoro_instance: Any = None
_kokoro_worker: subprocess.Popen[bytes] | None = None


def _get_http_client() -> Any:
    global _http_client
    if _http_client is not None:
        return _http_client
    with _http_lock:
        if _http_client is not None:
            return _http_client
        try:
            import httpx  # type: ignore

            _http_client = httpx.Client(timeout=15.0)
        except Exception:
            _http_client = False
    return _http_client


def clean_text_for_speech(raw: str, max_chars: int = 500) -> str:
    text = raw or ""
    text = re.sub(r"\s*\(obs-[a-f0-9]+\)", "", text)
    text = re.sub(r"\[([^\]]+)\]\([^\)]+\)", r"\1", text)
    text = re.sub(r"https?://\S+", "link", text)
    text = re.sub(r"```[\s\S]*?```", "", text)
    text = re.sub(r"[`*_~#]+", "", text)
    text = re.sub(r"\s+", " ", text).strip()
    if len(text) > max_chars:
        cutoff = text.rfind(".", 0, max_chars)
        text = text[: cutoff + 1] if cutoff > 80 else text[:max_chars].rstrip() + "..."
    return text


def _get_gemini_api_key() -> str | None:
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


def _extract_audio_b64(data: dict[str, Any]) -> str | None:
    out_audio = data.get("output_audio")
    if isinstance(out_audio, dict) and isinstance(out_audio.get("data"), str):
        return out_audio["data"]
    for step in reversed(data.get("steps") or []):
        if not isinstance(step, dict) or step.get("type") != "model_output":
            continue
        for item in reversed(step.get("content") or []):
            if isinstance(item, dict) and item.get("type") == "audio" and isinstance(item.get("data"), str):
                return item["data"]
    return None


def synthesize_gemini(
    text: str,
    voice: str = DEFAULT_GEMINI_VOICE,
    model: str = DEFAULT_GEMINI_MODEL,
    timeout: float = 12.0,
) -> bytes:
    api_key = _get_gemini_api_key()
    if not api_key:
        raise RuntimeError("No GEMINI_API_KEY found in env or macOS Keychain (noca-gemini-api-key).")

    payload = {
        "model": model,
        "input": [
            {
                "type": "user_input",
                "content": [
                    {
                        "type": "text",
                        "text": text,
                        "annotations": [
                            {
                                "type": "speech_metadata",
                                "style": DEFAULT_GEMINI_STYLE,
                            }
                        ],
                    }
                ],
            }
        ],
        "response_format": {"type": "audio"},
        "generation_config": {
            "speech_config": [{"voice": voice or DEFAULT_GEMINI_VOICE}]
        },
    }
    headers = {
        "x-goog-api-key": api_key,
        "Content-Type": "application/json",
    }

    client = _get_http_client()
    if client:
        try:
            resp = client.post(GEMINI_TTS_URL, json=payload, headers=headers, timeout=timeout)
            if resp.status_code >= 400:
                raise RuntimeError(f"Gemini TTS HTTP {resp.status_code}: {resp.text[:300]}")
            raw = resp.json()
        except RuntimeError:
            raise
        except Exception as exc:
            raise RuntimeError(f"Gemini TTS failed: {exc}") from exc
    else:
        req = urllib.request.Request(
            GEMINI_TTS_URL,
            data=json.dumps(payload).encode("utf-8"),
            headers=headers,
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            body = exc.read().decode("utf-8", errors="replace")
            raise RuntimeError(f"Gemini TTS HTTP {exc.code}: {body[:300]}") from exc
        except Exception as exc:
            raise RuntimeError(f"Gemini TTS failed: {exc}") from exc

    b64 = _extract_audio_b64(raw)
    if not b64:
        raise RuntimeError("Gemini TTS returned no audio data.")
    return base64.b64decode(b64)


def _load_kokoro() -> Any:
    global _kokoro_instance
    if _kokoro_instance is not None:
        return _kokoro_instance
    with _kokoro_lock:
        if _kokoro_instance is not None:
            return _kokoro_instance
        from kokoro_onnx import Kokoro  # type: ignore

        _kokoro_instance = Kokoro(str(KOKORO_MODEL_PATH), str(KOKORO_VOICES_PATH))
        return _kokoro_instance


def _samples_to_wav(samples: Any, sample_rate: int) -> bytes:
    import numpy as np

    pcm = np.clip(samples, -1.0, 1.0)
    int16 = (pcm * 32767.0).astype(np.int16)
    buf = io.BytesIO()
    with wave.open(buf, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(int16.tobytes())
    return buf.getvalue()


_KOKORO_WORKER_SCRIPT = r"""
import io, json, struct, sys, wave
import numpy as np
from kokoro_onnx import Kokoro

model_path, voices_path = sys.argv[1], sys.argv[2]
kokoro = Kokoro(model_path, voices_path)

for line in sys.stdin.buffer:
    if not line.strip():
        continue
    try:
        req = json.loads(line.decode("utf-8"))
        text = req["text"]
        voice = req.get("voice") or "af_heart"
        speed = float(req.get("speed") or 1.0)
        samples, sr = kokoro.create(text, voice=voice, speed=speed, lang="en-us")
        pcm = np.clip(np.asarray(samples, dtype=np.float32), -1.0, 1.0)
        int16 = (pcm * 32767.0).astype(np.int16)
        buf = io.BytesIO()
        with wave.open(buf, "wb") as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(int(sr))
            wf.writeframes(int16.tobytes())
        wav = buf.getvalue()
        sys.stdout.buffer.write(struct.pack(">I", len(wav)))
        sys.stdout.buffer.write(wav)
        sys.stdout.buffer.flush()
    except Exception:
        sys.stdout.buffer.write(struct.pack(">I", 0))
        sys.stdout.buffer.flush()
"""


def _ensure_kokoro_worker() -> subprocess.Popen[bytes]:
    global _kokoro_worker
    if _kokoro_worker is not None and _kokoro_worker.poll() is None:
        return _kokoro_worker
    if not KOKORO_VENV_PYTHON.is_file():
        raise RuntimeError(
            f"kokoro-onnx not installed in backend venv and {KOKORO_VENV_PYTHON} not found."
        )
    _kokoro_worker = subprocess.Popen(
        [
            str(KOKORO_VENV_PYTHON),
            "-c",
            _KOKORO_WORKER_SCRIPT,
            str(KOKORO_MODEL_PATH),
            str(KOKORO_VOICES_PATH),
        ],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    )
    return _kokoro_worker


def synthesize_kokoro(text: str, voice: str = DEFAULT_KOKORO_VOICE, speed: float = 1.0) -> bytes:
    if not KOKORO_MODEL_PATH.is_file() or not KOKORO_VOICES_PATH.is_file():
        raise RuntimeError(
            f"Kokoro model files missing in {KOKORO_DIR} "
            "(expected kokoro-v1.0.onnx and voices-v1.0.bin)."
        )
    try:
        import numpy as np

        kokoro = _load_kokoro()
        samples, sample_rate = kokoro.create(text, voice=voice or DEFAULT_KOKORO_VOICE, speed=speed, lang="en-us")
        return _samples_to_wav(np.asarray(samples, dtype=np.float32), int(sample_rate))
    except ModuleNotFoundError:
        with _kokoro_lock:
            worker = _ensure_kokoro_worker()
            assert worker.stdin is not None and worker.stdout is not None
            payload = (json.dumps({"text": text, "voice": voice or DEFAULT_KOKORO_VOICE, "speed": speed}) + "\n").encode("utf-8")
            try:
                worker.stdin.write(payload)
                worker.stdin.flush()
                header = worker.stdout.read(4)
                if len(header) != 4:
                    raise RuntimeError("kokoro worker exited unexpectedly")
                length = struct.unpack(">I", header)[0]
                if length == 0:
                    raise RuntimeError("kokoro worker failed to synthesize")
                wav = worker.stdout.read(length)
                if len(wav) != length:
                    raise RuntimeError("kokoro worker returned truncated audio")
                return wav
            except Exception:
                try:
                    worker.kill()
                except Exception:
                    pass
                global _kokoro_worker
                _kokoro_worker = None
                raise


def synthesize_speech(
    raw_text: str,
    voice: str | None = None,
    engine: str = "auto",
) -> tuple[bytes, str]:
    text = clean_text_for_speech(raw_text)
    if not text:
        raise ValueError("Nothing to speak after cleaning.")

    mode = (engine or "auto").lower()
    errors: list[str] = []

    if mode in ("auto", "gemini"):
        try:
            g_voice = voice if (voice and "_" not in voice) else DEFAULT_GEMINI_VOICE
            audio = synthesize_gemini(text, voice=g_voice)
            return audio, "gemini"
        except Exception as exc:
            errors.append(f"gemini: {exc}")
            if mode == "gemini":
                raise RuntimeError(errors[-1]) from exc

    if mode in ("auto", "kokoro"):
        try:
            k_voice = voice if (voice and "_" in voice) else DEFAULT_KOKORO_VOICE
            audio = synthesize_kokoro(text, voice=k_voice)
            return audio, "kokoro"
        except Exception as exc:
            errors.append(f"kokoro: {exc}")

    raise RuntimeError(" | ".join(errors) or "No TTS engine available.")


def tts_status() -> dict[str, Any]:
    try:
        import kokoro_onnx  # noqa: F401
        kokoro_pkg = True
    except Exception:
        kokoro_pkg = KOKORO_VENV_PYTHON.is_file()

    return {
        "gemini_key_present": _get_gemini_api_key() is not None,
        "gemini_model": DEFAULT_GEMINI_MODEL,
        "gemini_voice": DEFAULT_GEMINI_VOICE,
        "kokoro_package_installed": kokoro_pkg,
        "kokoro_venv_python": str(KOKORO_VENV_PYTHON),
        "kokoro_worker_warm": _kokoro_worker is not None and _kokoro_worker.poll() is None,
        "kokoro_model_present": KOKORO_MODEL_PATH.is_file() and KOKORO_VOICES_PATH.is_file(),
        "kokoro_dir": str(KOKORO_DIR),
        "kokoro_voice": DEFAULT_KOKORO_VOICE,
    }

from __future__ import annotations

import asyncio
import hmac
import json
import os
import re
import secrets
import urllib.error
import urllib.request
import uuid
from pathlib import Path
from typing import Any

from fastapi import FastAPI, HTTPException, Request, WebSocket, WebSocketDisconnect
from fastapi.responses import JSONResponse, Response

from .db import DATA_DIR, delete_routine, get_routine, init_db, list_history, list_routines, save_routine, update_history_state, upsert_history
from .models import TaskRespondRequest, TaskStartRequest, VisionAskRequest, VisionStepRequest
from .noca_client import NocaClient, NocaError
from .providers import call_vision, get_gemini_api_key
from .tts import synthesize_speech, tts_status

TOKEN_FILE = DATA_DIR / ".api_token"


def _load_or_create_api_token() -> str:
    env_token = os.environ.get("AVION_API_TOKEN", "").strip()
    if env_token:
        return env_token
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    if TOKEN_FILE.is_file():
        existing = TOKEN_FILE.read_text(encoding="utf-8").strip()
        if existing:
            return existing
    token = secrets.token_urlsafe(32)
    TOKEN_FILE.write_text(token, encoding="utf-8")
    os.chmod(TOKEN_FILE, 0o600)
    return token


API_TOKEN = _load_or_create_api_token()

app = FastAPI(title="Avion Agent Bridge", version="0.1.0")


@app.middleware("http")
async def local_auth_middleware(request: Request, call_next: Any) -> Response:
    # Block browser-origin requests (native URLSession never sends Origin)
    if request.headers.get("origin"):
        return JSONResponse(status_code=403, content={"detail": "Cross-origin requests are disabled."})
    if request.url.path == "/health":
        return await call_next(request)
    provided = request.headers.get("x-avion-token", "")
    if not provided or not hmac.compare_digest(provided, API_TOKEN):
        return JSONResponse(status_code=401, content={"detail": "Unauthorized"})
    return await call_next(request)


init_db()
noca = NocaClient()
TERMINAL_STATES = {"completed", "failed", "stopped", "cancelled"}


@app.get("/health")
async def health() -> dict[str, Any]:
    data = await noca.health()
    data["vision_direct"] = get_gemini_api_key() is not None
    return data


@app.post("/tasks")
async def start_task(req: TaskStartRequest) -> dict[str, Any]:
    task_id = req.task_id or f"task-{uuid.uuid4().hex[:8]}"
    try:
        res = await noca.start_task(task_id, req.query, approve_tools=req.approve_tools)
        upsert_history(task_id, "task", req.query, "starting")
        return res
    except NocaError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


@app.get("/tasks/{task_id}")
async def get_task(task_id: str) -> dict[str, Any]:
    try:
        return await noca.task_status(task_id)
    except NocaError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


@app.get("/tasks/{task_id}/result")
async def get_task_result(task_id: str) -> dict[str, Any]:
    try:
        return await noca.task_result(task_id)
    except NocaError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


@app.post("/tasks/{task_id}/stop")
async def stop_task(task_id: str) -> dict[str, Any]:
    try:
        res = await noca.stop_task(task_id)
        update_history_state(task_id, "stopped")
        return res
    except NocaError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


@app.post("/tasks/{task_id}/respond")
async def respond_task(task_id: str, req: TaskRespondRequest) -> dict[str, Any]:
    try:
        return await noca.respond_task(task_id, req.request_id, req.answer)
    except NocaError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


@app.websocket("/ws/tasks/{task_id}")
async def ws_task_stream(ws: WebSocket, task_id: str) -> None:
    if ws.headers.get("origin"):
        await ws.close(code=1008)
        return
    provided = ws.headers.get("x-avion-token") or ws.query_params.get("token", "")
    if not provided or not hmac.compare_digest(provided, API_TOKEN):
        await ws.close(code=1008)
        return
    await ws.accept()
    last_revision: Any = None
    last_seq: int = -1

    async def poll_loop() -> None:
        nonlocal last_revision, last_seq
        while True:
            try:
                status = await noca.task_status(task_id)
                rev = status.get("revision")
                if rev != last_revision:
                    last_revision = rev
                    await ws.send_json({"type": "status", "data": status})

                try:
                    ev_payload = await noca.task_events(task_id)
                    events = ev_payload.get("events", []) if isinstance(ev_payload, dict) else []
                    new_events = [e for e in events if isinstance(e.get("seq"), int) and e["seq"] > last_seq]
                    for ev in new_events:
                        last_seq = max(last_seq, ev["seq"])
                        await ws.send_json({"type": "event", "data": ev})
                except NocaError:
                    pass

                if status.get("state") in TERMINAL_STATES:
                    try:
                        final_payload = await noca.task_result(task_id)
                        summary = ""
                        for st in final_payload.get("steps", []) or []:
                            out = st.get("output") or {}
                            if out.get("conclusion"):
                                summary = out["conclusion"]
                                break
                        if not summary:
                            summary = (final_payload.get("final") or {}).get("conclusion", "")
                        upsert_history(
                            task_id,
                            "task",
                            final_payload.get("original_query") or final_payload.get("query") or task_id,
                            final_payload.get("state") or status.get("state") or "completed",
                            summary,
                        )
                        await ws.send_json({"type": "status", "data": final_payload})
                    except NocaError:
                        pass
                    await ws.send_json({"type": "done", "state": status.get("state")})
                    return
            except NocaError as exc:
                await ws.send_json({"type": "error", "message": str(exc)})
            await asyncio.sleep(3.0)

    async def control_loop() -> None:
        while True:
            msg = await ws.receive_json()
            action = msg.get("action")
            if action == "stop":
                res = await noca.stop_task(task_id)
                await ws.send_json({"type": "control_ack", "action": "stop", "data": res})
            elif action == "respond":
                res = await noca.respond_task(task_id, msg["request_id"], msg["answer"])
                await ws.send_json({"type": "control_ack", "action": "respond", "data": res})

    poller = asyncio.create_task(poll_loop())
    controller = asyncio.create_task(control_loop())
    try:
        done, pending = await asyncio.wait(
            {poller, controller}, return_when=asyncio.FIRST_COMPLETED
        )
        for task in pending:
            task.cancel()
    except WebSocketDisconnect:
        poller.cancel()
        controller.cancel()


def _parse_answer_and_caption(raw: str) -> tuple[str, str]:
    cleaned = raw.strip()
    parsed = _extract_json_object(cleaned)
    if isinstance(parsed, dict) and isinstance(parsed.get("answer"), str):
        ans = parsed["answer"].strip()
        cap = str(parsed.get("caption") or "").strip()
        return ans, cap
    return cleaned, ""


@app.post("/vision/ask")
async def vision_ask(req: VisionAskRequest) -> dict[str, Any]:
    dim_note = ""
    if req.pixel_width and req.pixel_height and req.logical_width and req.logical_height:
        dim_note = (
            f" (Image size: {req.pixel_width}x{req.pixel_height}px; "
            f"macOS logical screen: {int(req.logical_width)}x{int(req.logical_height)}pt.)"
        )
    system_prompt = (
        "You are Avion, a concise macOS screen assistant. "
        "Reply ONLY with valid JSON (no markdown fences): "
        '{"answer": "<normal complete answer>", "caption": "<ultra-short definitive answer, 1-5 words max, e.g. \'Wikipedia\' or \'72%\', NO filler like \'The heading is\'>"}.'
    )
    payload = {
        "model": req.model,
        "messages": [
            {"role": "system", "content": system_prompt},
            {
                "role": "user",
                "content": [
                    {"type": "text", "text": req.prompt + dim_note},
                    {
                        "type": "image_url",
                        "image_url": {"url": f"data:image/jpeg;base64,{req.image_base64}"},
                    },
                ],
            },
        ],
        "max_tokens": 1024,
    }
    try:
        data, used_provider = await asyncio.to_thread(call_vision, payload)
    except RuntimeError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc

    choices = data.get("choices") or []
    message = choices[0].get("message", {}) if choices else {}
    raw_answer = (message.get("content") or message.get("reasoning_content") or "").strip()
    clean_answer, short_caption = _parse_answer_and_caption(raw_answer)
    upsert_history(f"vision-{uuid.uuid4().hex[:8]}", "vision", req.prompt, "completed", clean_answer)
    return {
        "model": data.get("model", req.model),
        "provider": used_provider,
        "answer": clean_answer,
        "caption": short_caption,
        "usage": data.get("usage"),
    }


@app.get("/history")
async def get_history(limit: int = 25) -> dict[str, Any]:
    return {"items": list_history(limit=limit)}


@app.post("/tasks/clear-active")
async def clear_active_tasks() -> dict[str, Any]:
    try:
        stopped = await noca.clear_active_tasks()
        for tid in stopped:
            update_history_state(tid, "stopped")
        return {"stopped": stopped, "count": len(stopped)}
    except NocaError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


def _extract_json_object(raw: str) -> dict[str, Any]:
    cleaned = raw.strip()
    if cleaned.startswith("```"):
        cleaned = re.sub(r"^```(?:json)?\s*", "", cleaned)
        cleaned = re.sub(r"\s*```$", "", cleaned)
    try:
        obj = json.loads(cleaned)
        return obj if isinstance(obj, dict) else {}
    except json.JSONDecodeError:
        m = re.search(r"\{[\s\S]*\}", cleaned)
        if not m:
            return {}
        try:
            obj = json.loads(m.group(0))
            return obj if isinstance(obj, dict) else {}
        except json.JSONDecodeError:
            return {}


@app.post("/vision/ground")
async def vision_ground(req: VisionAskRequest) -> dict[str, Any]:
    system_prompt = (
        "You are a precise macOS UI grounding model. Locate the SINGLE UI element requested by the user, including small toolbar/address-bar icons. "
        "Reply ONLY with valid JSON (no markdown, no explanation): "
        '{"label": "<short name>", "x_norm": <0-1000 integer>, "y_norm": <0-1000 integer>, "found": true|false}. '
        "x_norm=0 is the left edge, 1000 is the right edge; y_norm=0 is the top edge, 1000 is the bottom edge."
    )
    payload = {
        "model": req.model,
        "messages": [
            {"role": "system", "content": system_prompt},
            {
                "role": "user",
                "content": [
                    {"type": "text", "text": f"Target element: {req.prompt}"},
                    {
                        "type": "image_url",
                        "image_url": {"url": f"data:image/jpeg;base64,{req.image_base64}"},
                    },
                ],
            },
        ],
        "max_tokens": 2048,
    }
    try:
        data, used_provider = await asyncio.to_thread(call_vision, payload)
    except RuntimeError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc

    choices = data.get("choices") or []
    message = choices[0].get("message", {}) if choices else {}
    raw = (message.get("content") or message.get("reasoning_content") or "").strip()
    parsed = _extract_json_object(raw)

    if not parsed or parsed.get("found") is False:
        return {"found": False, "raw": raw, "model": data.get("model", req.model), "provider": used_provider}

    x_norm = max(0.0, min(1000.0, float(parsed.get("x_norm", 0))))
    y_norm = max(0.0, min(1000.0, float(parsed.get("y_norm", 0))))
    logical_w = float(req.logical_width or 1710.0)
    logical_h = float(req.logical_height or 1112.0)

    return {
        "found": True,
        "label": str(parsed.get("label") or req.prompt),
        "x_norm": x_norm,
        "y_norm": y_norm,
        "logical_x": round((x_norm / 1000.0) * logical_w, 1),
        "logical_y": round((y_norm / 1000.0) * logical_h, 1),
        "model": data.get("model", req.model),
        "provider": used_provider,
    }


@app.post("/vision/step")
async def vision_step(req: VisionStepRequest) -> dict[str, Any]:
    system_prompt = (
        "You are a fast macOS desktop agent executing a multi-step goal visually. "
        "Look at the CURRENT screenshot and prior action history. "
        "Return a short, confident BATCH of 1 to 4 sequential actions to make fast progress before re-checking the screen. "
        "Example: to open a site in the active browser, chain [hotkey cmd+t, wait 0.25, type https://example.com enter=true]. "
        "If the goal is ALREADY visually satisfied, return actions with a single done action. "
        "Do NOT repeat the exact same click from prior actions unless the screen clearly did not respond. "
        "Reply ONLY with valid JSON (no markdown, no extra text):\n"
        '{"thought":"<brief>","actions":[ ... ]}\n'
        "Allowed action objects:\n"
        '1) {"action":"click","label":"<target>","x_norm":<0-1000>,"y_norm":<0-1000>}\n'
        '2) {"action":"type","text":"<text>","press_enter":true|false}\n'
        '3) {"action":"hotkey","keys":["cmd","t"]}\n'
        '4) {"action":"scroll","dy":<-500..500 integer, negative scrolls down>}\n'
        '5) {"action":"wait","seconds":<0.15-2.0>}\n'
        '6) {"action":"done","summary":"<result>","caption":"<1-5 word definitive answer, e.g. \'Wikipedia\', no filler>"}\n'
        '7) {"action":"fail","reason":"<why>"}'
    )
    hist_text = "\n".join(f"- {h}" for h in req.history[-8:]) if req.history else "(none yet)"
    user_text = f"Goal: {req.goal}\n\nPrior actions:\n{hist_text}\n\nReturn the next action batch."
    payload = {
        "model": req.model,
        "messages": [
            {"role": "system", "content": system_prompt},
            {
                "role": "user",
                "content": [
                    {"type": "text", "text": user_text},
                    {
                        "type": "image_url",
                        "image_url": {"url": f"data:image/jpeg;base64,{req.image_base64}"},
                    },
                ],
            },
        ],
        "max_tokens": 512,
        "temperature": 0.0,
    }
    try:
        data, used_provider = await asyncio.to_thread(call_vision, payload)
    except RuntimeError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc

    choices = data.get("choices") or []
    message = choices[0].get("message", {}) if choices else {}
    raw = (message.get("content") or message.get("reasoning_content") or "").strip()
    parsed = _extract_json_object(raw)
    if not parsed:
        return {"thought": "", "actions": [{"action": "fail", "reason": f"Unparseable response: {raw[:160]}"}]}

    raw_actions = parsed.get("actions")
    if not isinstance(raw_actions, list) or not raw_actions:
        # Backward compat if model returns a single action object
        raw_actions = [parsed] if "action" in parsed else []

    lw = float(req.logical_width or 1710.0)
    lh = float(req.logical_height or 1112.0)
    normalized: list[dict[str, Any]] = []
    for item in raw_actions[:4]:
        if not isinstance(item, dict) or "action" not in item:
            continue
        if item.get("action") == "click":
            x_norm = max(0.0, min(1000.0, float(item.get("x_norm", 0))))
            y_norm = max(0.0, min(1000.0, float(item.get("y_norm", 0))))
            item["x_norm"] = x_norm
            item["y_norm"] = y_norm
            item["logical_x"] = round((x_norm / 1000.0) * lw, 1)
            item["logical_y"] = round((y_norm / 1000.0) * lh, 1)
        normalized.append(item)

    if not normalized:
        return {"thought": "", "actions": [{"action": "fail", "reason": f"No valid actions: {raw[:160]}"}]}

    return {
        "thought": str(parsed.get("thought") or ""),
        "actions": normalized,
        "model": data.get("model", req.model),
        "provider": used_provider,
    }



from pydantic import BaseModel, Field

class RouteRequest(BaseModel):
    prompt: str = Field(..., min_length=1)




def _run_quick_cmd(args: list[str], timeout: float = 5.0) -> tuple[bool, str]:
    import subprocess
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        out = (r.stdout or r.stderr).strip()
        return r.returncode == 0, out
    except Exception as exc:
        return False, str(exc)

def _get_brightness() -> float | None:
    try:
        import ctypes
        cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
        cg.CGMainDisplayID.restype = ctypes.c_uint32
        ds = ctypes.CDLL("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices")
        ds.DisplayServicesGetBrightness.argtypes = [ctypes.c_uint32, ctypes.POINTER(ctypes.c_float)]
        ds.DisplayServicesGetBrightness.restype = ctypes.c_int
        val = ctypes.c_float(0.0)
        if ds.DisplayServicesGetBrightness(cg.CGMainDisplayID(), ctypes.byref(val)) == 0:
            return max(0.0, min(1.0, float(val.value)))
    except Exception:
        pass
    return None


def _set_brightness(level_pct: int) -> tuple[bool, str]:
    clamped = max(0, min(100, int(level_pct)))
    frac = clamped / 100.0
    try:
        import ctypes
        cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
        cg.CGMainDisplayID.restype = ctypes.c_uint32
        ds = ctypes.CDLL("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices")
        ds.DisplayServicesSetBrightness.argtypes = [ctypes.c_uint32, ctypes.c_float]
        ds.DisplayServicesSetBrightness.restype = ctypes.c_int
        if ds.DisplayServicesSetBrightness(cg.CGMainDisplayID(), ctypes.c_float(frac)) == 0:
            return True, f"Set brightness to {clamped}%."
    except Exception:
        pass
    ok, _ = _run_quick_cmd(["brightness", f"{frac:.2f}"])
    if ok:
        return True, f"Set brightness to {clamped}%."
    ok2, _ = _run_quick_cmd(["/opt/homebrew/bin/brightness", f"{frac:.2f}"])
    if ok2:
        return True, f"Set brightness to {clamped}%."
    return False, "Could not set brightness directly on this display."


def _adjust_brightness(delta_pct: int) -> tuple[bool, str]:
    cur = _get_brightness()
    if cur is not None:
        target = max(0, min(100, int(round(cur * 100)) + delta_pct))
        return _set_brightness(target)
    key_code = 144 if delta_pct > 0 else 145
    script = f'tell application "System Events" to repeat 2 times\nkey code {key_code}\nend repeat'
    ok, _ = _run_quick_cmd(["osascript", "-e", script])
    if ok:
        return True, "Brightness increased." if delta_pct > 0 else "Brightness decreased."
    return False, "Could not adjust brightness."


def _set_dnd(enable: bool) -> tuple[bool, str]:
    state = "On" if enable else "Off"
    candidates = [
        f"Turn Do Not Disturb {state}",
        f"Do Not Disturb {state}",
        f"DND {state}",
        f"Set Do Not Disturb {state}",
    ]
    ok_list, listed = _run_quick_cmd(["shortcuts", "list"], timeout=4.0)
    if ok_list:
        available = {line.strip().lower(): line.strip() for line in listed.splitlines() if line.strip()}
        for cand in candidates:
            actual = available.get(cand.lower())
            if actual:
                ok_run, err = _run_quick_cmd(["shortcuts", "run", actual], timeout=8.0)
                if ok_run:
                    return True, f"Do Not Disturb turned {state.lower()}."
                return False, f"Shortcut '{actual}' failed: {err}"
    return (
        False,
        f"Create a 1-action Shortcut named 'Turn Do Not Disturb {state}' (Set Focus → Do Not Disturb → {state}) in the Shortcuts app for instant DND control.",
    )



@app.post("/route")
async def smart_route(req: RouteRequest) -> dict[str, Any]:
    raw = req.prompt.strip()
    low = raw.lower()

    # Save or update a reusable routine: "save routine morning: open Safari; open Notes"
    m_save = re.match(r"^(?:save|update|remember)\s+routine\s+([a-zA-Z0-9 _-]{2,32})\s*:\s*(.+)$", raw, flags=re.IGNORECASE)
    if m_save:
        r_name = m_save.group(1).strip().lower()
        r_cmds = m_save.group(2).strip()
        existed = get_routine(r_name) is not None
        save_routine(r_name, r_cmds)
        verb = "Updated" if existed else "Saved"
        return {"mode": "instant", "summary": f"{verb} routine '{r_name}': {r_cmds}"}

    # Delete a saved routine: "delete routine morning" / "remove routine morning"
    m_del = re.match(r"^(?:delete|remove)\s+routine\s+([a-zA-Z0-9 _-]{2,32})$", raw, flags=re.IGNORECASE)
    if m_del:
        r_name = m_del.group(1).strip().lower()
        if delete_routine(r_name):
            return {"mode": "instant", "summary": f"Deleted routine '{r_name}'."}
        return {"mode": "instant", "summary": f"Routine '{r_name}' not found."}

    # List saved routines
    if re.fullmatch(r"(?:list|show|my)\s+routines\??", low):
        items = list_routines()
        if not items:
            return {"mode": "instant", "summary": "No saved routines yet."}
        lines = [f"{r['name']}: {r['commands']}" for r in items]
        return {"mode": "instant", "summary": "Saved routines: " + " | ".join(lines)}

    # Trigger a saved routine by name
    saved = get_routine(low)
    if saved:
        executed: list[str] = []
        for part in [c.strip() for c in saved["commands"].split(";") if c.strip()]:
            sub = await smart_route(RouteRequest(prompt=part))
            executed.append(sub.get("summary") or part)
        return {"mode": "instant", "summary": f"Ran routine '{saved['name']}': " + " · ".join(executed)}

    # Explicit NOCA sandbox prefix
    if low.startswith(("noca:", "sandbox:", "chrome:")):
        cleaned = raw.split(":", 1)[1].strip() or raw
        return {"mode": "noca", "query": cleaned}

    # Instant macOS info queries (< 100ms, zero API cost)
    if re.fullmatch(r"(what('s| is) the )?(current )?time( right now| now)?\??", low):
        ok, out = await asyncio.to_thread(_run_quick_cmd, ["date", "+%A, %B %d, %Y at %I:%M %p"])
        if ok:
            return {"mode": "instant", "summary": out}

    if "free disk" in low or "disk space" in low or "storage left" in low:
        ok, out = await asyncio.to_thread(_run_quick_cmd, ["df", "-h", "/"])
        if ok:
            lines = out.splitlines()
            if len(lines) >= 2:
                parts = lines[1].split()
                if len(parts) >= 4:
                    return {"mode": "instant", "summary": f"Free disk space on /: {parts[3]} available (of {parts[1]})"}
            return {"mode": "instant", "summary": out}

    if "battery" in low:
        ok, out = await asyncio.to_thread(_run_quick_cmd, ["pmset", "-g", "batt"])
        if ok:
            m = re.search(r"(\d+%)\s*;\s*([^;]+)", out)
            if m:
                return {"mode": "instant", "summary": f"Battery: {m.group(1)} ({m.group(2).strip()})"}
            return {"mode": "instant", "summary": out}

    # Instant app open (simple single-app launch, not multi-step)
    m_app = re.fullmatch(r"(?:open|launch|start)\s+([a-zA-Z0-9 ._-]{2,40})", raw, flags=re.IGNORECASE)
    if m_app and not any(w in low for w in (" and ", " then ", "tab", "http", ".com", ".org", ".io", "page", "site", "search")):
        app_name = m_app.group(1).strip()
        ok, out = await asyncio.to_thread(_run_quick_cmd, ["open", "-a", app_name])
        if ok:
            return {"mode": "instant", "summary": f"Opened {app_name}."}

    # Instant browser URL open (e.g. "in safari, open new tab and go to youtube.com" or "open youtube.com in safari")
    m_burl1 = re.fullmatch(
        r"(?:in\s+)?(safari|chrome|google chrome)[,\s]+(?:open\s+(?:a\s+)?new\s+tab\s+and\s+)?(?:go\s*to|goto|open|navigate\s+to|visit)\s+(https?://\S+|(?:www\.)?[a-zA-Z0-9-]+\.(?:com|org|net|io|dev|ai|in|co|edu)(?:/\S*)?)",
        raw,
        flags=re.IGNORECASE,
    )
    m_burl2 = re.fullmatch(
        r"(?:open\s+(?:a\s+)?new\s+tab\s+and\s+)?(?:go\s*to|goto|open|navigate\s+to|visit)\s+(https?://\S+|(?:www\.)?[a-zA-Z0-9-]+\.(?:com|org|net|io|dev|ai|in|co|edu)(?:/\S*)?)\s+(?:in|on)\s+(safari|chrome|google chrome)",
        raw,
        flags=re.IGNORECASE,
    )
    if m_burl1 or m_burl2:
        if m_burl1:
            browser_raw, target = m_burl1.group(1).lower(), m_burl1.group(2)
        else:
            target, browser_raw = m_burl2.group(1), m_burl2.group(2).lower()
        app_name = "Safari" if "safari" in browser_raw else "Google Chrome"
        if not target.startswith("http"):
            target = "https://" + target
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["open", "-a", app_name, target])
        if ok:
            return {"mode": "instant", "summary": f"Opened {target} in {app_name}."}

    # Instant URL open
    m_url = re.fullmatch(r"(?:open|go to)\s+(https?://\S+|(?:www\.)?[a-zA-Z0-9-]+\.(?:com|org|net|io|dev|ai|in)(?:/\S*)?)", raw, flags=re.IGNORECASE)
    if m_url:
        target = m_url.group(1)
        if not target.startswith("http"):
            target = "https://" + target
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["open", target])
        if ok:
            return {"mode": "instant", "summary": f"Opened {target}."}

    # Instant web search (skips screenshots and LLM entirely)
    m_search = re.fullmatch(r"(?:google|search(?: for| google for)?)\s+(.+)", raw, flags=re.IGNORECASE)
    if m_search:
        from urllib.parse import quote_plus
        q = m_search.group(1).strip()
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["open", f"https://www.google.com/search?q={quote_plus(q)}"])
        if ok:
            return {"mode": "instant", "summary": f"Searched Google for {q}."}

    m_yt = re.fullmatch(r"(?:youtube|search youtube for)\s+(.+)", raw, flags=re.IGNORECASE)
    if m_yt:
        from urllib.parse import quote_plus
        q = m_yt.group(1).strip()
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["open", f"https://www.youtube.com/results?search_query={quote_plus(q)}"])
        if ok:
            return {"mode": "instant", "summary": f"Searched YouTube for {q}."}

    # Instant app quit
    m_quit = re.fullmatch(r"(?:quit|close)\s+([a-zA-Z0-9 ._-]{2,40})", raw, flags=re.IGNORECASE)
    if m_quit:
        app_name = m_quit.group(1).strip()
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["osascript", "-e", f'tell application "{app_name}" to quit'])
        if ok:
            return {"mode": "instant", "summary": f"Closed {app_name}."}

    # Instant volume and appearance controls
    if re.fullmatch(r"(?:mute|mute volume|mute audio)", low):
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["osascript", "-e", "set volume with output muted"])
        if ok:
            return {"mode": "instant", "summary": "Muted audio."}
    if re.fullmatch(r"(?:unmute|unmute volume|unmute audio)", low):
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["osascript", "-e", "set volume without output muted"])
        if ok:
            return {"mode": "instant", "summary": "Unmuted audio."}
    m_vol = re.fullmatch(r"(?:set )?volume (?:to )?(\d{1,3})%?", low)
    if m_vol:
        lvl = max(0, min(100, int(m_vol.group(1))))
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["osascript", "-e", f"set volume output volume {lvl}"])
        if ok:
            return {"mode": "instant", "summary": f"Set volume to {lvl}%."}
    if re.fullmatch(r"(?:volume up|increase volume|turn up (?:the )?volume|louder)", low):
        ok, _ = await asyncio.to_thread(
            _run_quick_cmd,
            ["osascript", "-e", "set volume output volume ((output volume of (get volume settings)) + 15)"],
        )
        if ok:
            return {"mode": "instant", "summary": "Volume up."}
    if re.fullmatch(r"(?:volume down|decrease volume|turn down (?:the )?volume|quieter|softer)", low):
        ok, _ = await asyncio.to_thread(
            _run_quick_cmd,
            ["osascript", "-e", "set volume output volume ((output volume of (get volume settings)) - 15)"],
        )
        if ok:
            return {"mode": "instant", "summary": "Volume down."}
    if re.fullmatch(r"(?:max|full) volume", low):
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["osascript", "-e", "set volume output volume 100"])
        if ok:
            return {"mode": "instant", "summary": "Set volume to 100%."}
    if re.fullmatch(r"(?:min|zero) volume", low):
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["osascript", "-e", "set volume output volume 0"])
        if ok:
            return {"mode": "instant", "summary": "Set volume to 0%."}

    # Instant brightness controls (DisplayServices -> brightness CLI -> key codes)
    m_br = re.fullmatch(r"(?:set )?(?:screen )?brightness (?:to )?(\d{1,3})%?", low)
    if m_br:
        lvl = max(0, min(100, int(m_br.group(1))))
        _, msg = await asyncio.to_thread(_set_brightness, lvl)
        return {"mode": "instant", "summary": msg}
    if re.fullmatch(r"(?:brightness up|increase brightness|turn up (?:the )?brightness|brighter|screen brighter)", low):
        _, msg = await asyncio.to_thread(_adjust_brightness, 15)
        return {"mode": "instant", "summary": msg}
    if re.fullmatch(r"(?:brightness down|decrease brightness|turn down (?:the )?brightness|dimmer|dim (?:the )?screen)", low):
        _, msg = await asyncio.to_thread(_adjust_brightness, -15)
        return {"mode": "instant", "summary": msg}
    if re.fullmatch(r"(?:max|full) brightness", low):
        _, msg = await asyncio.to_thread(_set_brightness, 100)
        return {"mode": "instant", "summary": msg}
    if re.fullmatch(r"(?:min|lowest) brightness", low):
        _, msg = await asyncio.to_thread(_set_brightness, 5)
        return {"mode": "instant", "summary": msg}

    # Instant Do Not Disturb (macOS Focus via Shortcuts app)
    if re.fullmatch(r"(?:turn |enable |switch )?(?:on )?(?:dnd|do not disturb)(?: on)?", low) and not low.endswith("off") and not low.startswith(("turn off", "disable")):
        _, msg = await asyncio.to_thread(_set_dnd, True)
        return {"mode": "instant", "summary": msg}
    if re.fullmatch(r"(?:turn off |disable |stop )?(?:dnd|do not disturb)(?: off)?", low):
        _, msg = await asyncio.to_thread(_set_dnd, False)
        return {"mode": "instant", "summary": msg}
    if re.fullmatch(r"(?:turn |enable )?dark mode(?: on)?", low):
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["osascript", "-e", 'tell app "System Events" to tell appearance preferences to set dark mode to true'])
        if ok:
            return {"mode": "instant", "summary": "Dark mode on."}
    if re.fullmatch(r"(?:turn |disable )?(?:light mode|dark mode off)", low):
        ok, _ = await asyncio.to_thread(_run_quick_cmd, ["osascript", "-e", 'tell app "System Events" to tell appearance preferences to set dark mode to false'])
        if ok:
            return {"mode": "instant", "summary": "Light mode on."}

    # Default: fast action-chained visual loop
    return {"mode": "visual", "query": raw}


@app.get("/routines")
async def api_list_routines() -> dict[str, Any]:
    return {"items": list_routines()}


@app.delete("/routines/{name}")
async def api_delete_routine(name: str) -> dict[str, Any]:
    if not delete_routine(name):
        raise HTTPException(status_code=404, detail=f"Routine '{name}' not found")
    return {"deleted": name.strip().lower()}


class TTSRequest(BaseModel):
    text: str = Field(..., min_length=1)
    voice: str | None = None
    engine: str = "auto"


@app.get("/tts/status")
async def api_tts_status() -> dict[str, Any]:
    return await asyncio.to_thread(tts_status)


@app.post("/tts")
async def api_tts(req: TTSRequest) -> Response:
    try:
        audio_bytes, used_engine = await asyncio.to_thread(
            synthesize_speech, req.text, req.voice, req.engine
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    return Response(
        content=audio_bytes,
        media_type="audio/wav",
        headers={"X-TTS-Engine": used_engine},
    )


class TextAskRequest(BaseModel):
    prompt: str = Field(..., min_length=1)
    text: str = Field(..., min_length=1)


@app.post("/text/ask")
async def text_ask(req: TextAskRequest) -> dict[str, Any]:
    snippet = req.text.strip()[:6000]
    payload = {
        "model": "noca/vision",
        "messages": [
            {
                "role": "system",
                "content": (
                    "You are Avion, a concise macOS assistant. Answer clearly and directly based on the provided selected/clipboard text. "
                    "Reply ONLY with valid JSON (no markdown fences): "
                    '{"answer": "<normal concise answer>", "caption": "<ultra-short definitive answer, 1-5 words max, e.g. \'Wikipedia\' or \'72%\', no filler phrases like \'The answer is\'>"}'
                ),
            },
            {
                "role": "user",
                "content": f"Instruction: {req.prompt}\n\nText:\n{snippet}",
            },
        ],
        "max_tokens": 512,
        "temperature": 0.2,
    }
    try:
        data, used_provider = await asyncio.to_thread(call_vision, payload)
    except RuntimeError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc

    choices = data.get("choices") or []
    message = choices[0].get("message", {}) if choices else {}
    raw = (message.get("content") or message.get("reasoning_content") or "").strip()
    answer, caption = _parse_answer_and_caption(raw)
    upsert_history(f"text-{uuid.uuid4().hex[:8]}", "text", req.prompt, "completed", answer)
    return {
        "model": data.get("model", "gemini-flash-lite-latest"),
        "provider": used_provider,
        "answer": answer,
        "caption": caption,
    }

from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
from typing import Any, Optional

HOME = Path.home()
DEFAULT_SANDBOX = os.environ.get("NOCA_SANDBOX", "mac-agent")
DEFAULT_VM = os.environ.get("NOCA_VM", "macbook")


def _build_env() -> dict[str, str]:
    env = os.environ.copy()
    extra_paths = [
        str(HOME / ".local/bin"),
        "/opt/homebrew/bin",
        "/usr/local/bin",
    ]
    env["PATH"] = ":".join(extra_paths + [env.get("PATH", "")])
    env.setdefault("DOCKER_HOST", f"unix://{HOME}/.colima/default/docker.sock")
    return env


class NocaError(RuntimeError):
    def __init__(self, message: str, returncode: int = 1, stderr: str = ""):
        super().__init__(message)
        self.returncode = returncode
        self.stderr = stderr


class NocaClient:
    def __init__(self, sandbox: str = DEFAULT_SANDBOX, vm: str = DEFAULT_VM) -> None:
        self.sandbox = sandbox
        self.vm = vm

    async def _run(self, *args: str, timeout: float = 30.0) -> str:
        proc = await asyncio.create_subprocess_exec(
            "noca",
            *args,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
            env=_build_env(),
        )
        try:
            stdout, stderr = await asyncio.wait_for(proc.communicate(), timeout=timeout)
        except asyncio.TimeoutError:
            proc.kill()
            await proc.wait()
            raise NocaError(f"noca {' '.join(args)} timed out after {timeout}s", returncode=124)

        out = stdout.decode("utf-8", errors="replace").strip()
        err = stderr.decode("utf-8", errors="replace").strip()
        if proc.returncode != 0:
            raise NocaError(err or out or f"noca exited {proc.returncode}", proc.returncode, err)
        return out

    async def _run_json(self, *args: str, timeout: float = 30.0) -> dict[str, Any]:
        out = await self._run(*args, timeout=timeout)
        try:
            return json.loads(out)
        except json.JSONDecodeError:
            return {"raw": out}

    async def health(self) -> dict[str, Any]:
        async def probe(name: str, *args: str) -> dict[str, Any]:
            try:
                out = await self._run(*args, timeout=15.0)
                return {"ok": True, "detail": out.splitlines()[0] if out else "ok"}
            except NocaError as exc:
                return {"ok": False, "error": str(exc)}

        gateway, router, vm, sandbox = await asyncio.gather(
            probe("gateway", "gateway", "status"),
            probe("router", "router", "status"),
            probe("vm", "vm", "test", self.vm),
            probe("sandbox", "sandbox", "status", self.sandbox),
        )
        return {
            "ok": all(x["ok"] for x in (gateway, router, vm, sandbox)),
            "sandbox": self.sandbox,
            "vm": self.vm,
            "services": {
                "gateway": gateway,
                "router": router,
                "vm": vm,
                "sandbox": sandbox,
            },
        }

    async def start_task(
        self, task_id: str, query: str, approve_tools: bool = False
    ) -> dict[str, Any]:
        args = ["task", "start", self.sandbox, "--task-id", task_id, "--query", query]
        if approve_tools:
            args.append("--approve-tools")
        out = await self._run(*args, timeout=30.0)
        return {"task_id": task_id, "sandbox": self.sandbox, "message": out}

    async def task_status(self, task_id: str) -> dict[str, Any]:
        return await self._run_json("task", "status", self.sandbox, "--task-id", task_id)

    async def task_result(self, task_id: str) -> dict[str, Any]:
        return await self._run_json("task", "result", self.sandbox, "--task-id", task_id)

    async def task_events(self, task_id: str) -> dict[str, Any]:
        return await self._run_json("task", "events", self.sandbox, "--task-id", task_id, timeout=60.0)

    async def stop_task(self, task_id: str) -> dict[str, Any]:
        out = await self._run("task", "stop", self.sandbox, "--task-id", task_id, timeout=45.0)
        return {"task_id": task_id, "message": out or "stop requested"}

    async def respond_task(self, task_id: str, request_id: str, answer: str) -> dict[str, Any]:
        cleaned = answer.strip()
        if cleaned.lower() in {"approve", "deny"}:
            flag, value = "--decision", cleaned.lower()
        else:
            flag, value = "--message", cleaned
        out = await self._run(
            "task",
            "respond",
            self.sandbox,
            "--task-id",
            task_id,
            "--request-id",
            request_id,
            flag,
            value,
            timeout=30.0,
        )
        return {"task_id": task_id, "request_id": request_id, "message": out or "submitted"}

    async def list_tasks(self) -> list[dict[str, Any]]:
        data = await self._run_json("task", "list", self.sandbox, timeout=20.0)
        tasks = data.get("tasks", []) if isinstance(data, dict) else []
        return tasks if isinstance(tasks, list) else []

    async def clear_active_tasks(self) -> list[str]:
        active_states = {"running", "starting", "planning", "awaiting_feedback", "awaiting_input"}
        stopped: list[str] = []
        for task in await self.list_tasks():
            tid = task.get("task_id")
            state = task.get("state")
            if tid and state in active_states:
                try:
                    await self.stop_task(tid)
                    stopped.append(tid)
                except NocaError:
                    pass
        return stopped

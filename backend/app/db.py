from __future__ import annotations

import os
import shutil
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

LEGACY_DB_PATH = Path(__file__).resolve().parent.parent / "avion.db"
DATA_DIR = Path(
    os.environ.get(
        "AVION_DATA_DIR",
        str(Path.home() / "Library" / "Application Support" / "Avion"),
    )
)
DB_PATH = DATA_DIR / "avion.db"


def _connect() -> sqlite3.Connection:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    if not DB_PATH.exists() and LEGACY_DB_PATH.exists():
        try:
            shutil.copy2(LEGACY_DB_PATH, DB_PATH)
        except OSError:
            pass
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    return conn


def init_db() -> None:
    with _connect() as conn:
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS history (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                query TEXT NOT NULL,
                state TEXT NOT NULL,
                summary TEXT DEFAULT '',
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """
        )
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS routines (
                name TEXT PRIMARY KEY,
                commands TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """
        )


def upsert_history(
    item_id: str,
    kind: str,
    query: str,
    state: str,
    summary: str = "",
) -> None:
    now = datetime.now(timezone.utc).isoformat()
    with _connect() as conn:
        existing = conn.execute(
            "SELECT created_at, summary FROM history WHERE id = ?", (item_id,)
        ).fetchone()
        created_at = existing["created_at"] if existing else now
        final_summary = summary if summary else (existing["summary"] if existing else "")
        conn.execute(
            """
            INSERT OR REPLACE INTO history (id, kind, query, state, summary, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            (item_id, kind, query, state, final_summary, created_at, now),
        )


def list_history(limit: int = 25) -> list[dict[str, Any]]:
    with _connect() as conn:
        rows = conn.execute(
            "SELECT id, kind, query, state, summary, created_at, updated_at FROM history ORDER BY updated_at DESC LIMIT ?",
            (limit,),
        ).fetchall()
        return [dict(r) for r in rows]


def update_history_state(item_id: str, state: str) -> None:
    now = datetime.now(timezone.utc).isoformat()
    with _connect() as conn:
        conn.execute(
            "UPDATE history SET state = ?, updated_at = ? WHERE id = ?",
            (state, now, item_id),
        )


def save_routine(name: str, commands: str) -> None:
    now = datetime.now(timezone.utc).isoformat()
    with _connect() as conn:
        conn.execute(
            "INSERT OR REPLACE INTO routines (name, commands, updated_at) VALUES (?, ?, ?)",
            (name.strip().lower(), commands.strip(), now),
        )


def get_routine(name: str) -> Optional[dict[str, Any]]:
    with _connect() as conn:
        row = conn.execute(
            "SELECT name, commands, updated_at FROM routines WHERE name = ?",
            (name.strip().lower(),),
        ).fetchone()
        return dict(row) if row else None


def list_routines() -> list[dict[str, Any]]:
    with _connect() as conn:
        rows = conn.execute(
            "SELECT name, commands, updated_at FROM routines ORDER BY name ASC"
        ).fetchall()
        return [dict(r) for r in rows]


def delete_routine(name: str) -> bool:
    with _connect() as conn:
        cur = conn.execute(
            "DELETE FROM routines WHERE name = ?",
            (name.strip().lower(),),
        )
        return cur.rowcount > 0

"""SQLite connection helpers.

The warehouse is a single SQLite file. That choice is deliberate: the whole
project has to be reproducible with `python -m analytics build` and no server,
no container, and no credentials. Everything that matters here -- the DAG, the
incremental strategy, the test suite, the window-function SQL -- transfers to
Postgres/BigQuery/Snowflake unchanged in shape.
"""

from __future__ import annotations

import hashlib
import sqlite3
from pathlib import Path

from .config import DB_PATH, ensure_dirs

PRAGMAS = [
    "PRAGMA journal_mode = WAL",
    "PRAGMA synchronous = NORMAL",
    "PRAGMA temp_store = MEMORY",
    "PRAGMA cache_size = -131072",   # 128 MB page cache
    "PRAGMA foreign_keys = ON",
]


def connect(path: Path | str = DB_PATH) -> sqlite3.Connection:
    ensure_dirs()
    conn = sqlite3.connect(str(path))
    conn.row_factory = sqlite3.Row
    for pragma in PRAGMAS:
        conn.execute(pragma)
    return conn


def table_exists(conn: sqlite3.Connection, name: str) -> bool:
    row = conn.execute(
        "SELECT type FROM sqlite_master WHERE name = ? AND type IN ('table','view')", (name,)
    ).fetchone()
    return row is not None


def relation_type(conn: sqlite3.Connection, name: str) -> str | None:
    row = conn.execute(
        "SELECT type FROM sqlite_master WHERE name = ? AND type IN ('table','view')", (name,)
    ).fetchone()
    return row["type"] if row else None


def row_count(conn: sqlite3.Connection, name: str) -> int:
    return conn.execute(f"SELECT COUNT(*) AS n FROM {name}").fetchone()["n"]


def columns(conn: sqlite3.Connection, name: str) -> list[str]:
    return [r["name"] for r in conn.execute(f"PRAGMA table_info({name})")]


def checksum(conn: sqlite3.Connection, name: str) -> str:
    """Order-independent content hash of a relation.

    Used to prove that an incremental run lands on exactly the same rows as a
    full refresh. Each row is hashed on its own and the digests are XOR-folded,
    so the result does not depend on the order rows come back in.
    """
    acc = 0
    cols = columns(conn, name)
    select = ", ".join(f"CAST(COALESCE({c}, char(1)) AS TEXT)" for c in cols)
    for row in conn.execute(f"SELECT {select} FROM {name}"):
        digest = hashlib.blake2b("\x1f".join(row).encode("utf-8"), digest_size=16).digest()
        acc ^= int.from_bytes(digest, "big")
    return f"{acc:032x}"

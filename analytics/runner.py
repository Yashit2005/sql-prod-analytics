"""A small transformation runner: parse, order, template and materialise models.

This is the piece that turns a directory of `.sql` files into a warehouse. It is
intentionally a few hundred lines rather than a framework, but it does the four
things a transformation tool has to do:

1.  **Read the contract.** Every model declares its own name, materialisation
    and upstream dependencies in a comment header. Nothing is inferred by
    string-matching table names out of the query body, which is fragile.
2.  **Order the work.** Dependencies form a DAG; the runner topologically sorts
    it, refuses to run on a cycle, and reports the critical path.
3.  **Render.** A deliberately tiny template layer supplies `{{ this }}` and an
    `{% if is_incremental %}` block, which is all that is needed to write one
    query that serves both the first full build and every later incremental run.
4.  **Materialise and record.** View / table / incremental, plus post-hook
    indexes, with row counts and timings written to `_run_log` so that a slow
    model is a query away rather than a guess.
"""

from __future__ import annotations

import re
import sqlite3
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

from .config import MODEL_DIRS, SQL_DIR
from .db import relation_type, row_count, table_exists

VALID_MATERIALIZATIONS = {"view", "table", "incremental"}

HEADER_RE = re.compile(r"^\s*--\s*([a-z_]+)\s*:\s*(.*?)\s*$")
INCREMENTAL_BLOCK_RE = re.compile(
    r"\{%\s*if\s+is_incremental\s*%\}(.*?)\{%\s*endif\s*%\}", re.DOTALL
)

RUN_LOG_DDL = """
CREATE TABLE IF NOT EXISTS _run_log (
    run_id          TEXT,
    run_started_at  TEXT,
    model           TEXT,
    layer           TEXT,
    materialization TEXT,
    strategy        TEXT,
    status          TEXT,
    rows_after      INTEGER,
    rows_written    INTEGER,
    duration_ms     REAL,
    message         TEXT
);
"""


VERIFICATION_DDL = """
CREATE TABLE IF NOT EXISTS _verification (
    checked_at            TEXT,
    model                 TEXT,
    incremental_rows      INTEGER,
    incremental_checksum  TEXT,
    full_refresh_rows     INTEGER,
    full_refresh_checksum TEXT,
    matches               INTEGER
);
"""


class ModelError(RuntimeError):
    pass


# --------------------------------------------------------------------------
# Parsing
# --------------------------------------------------------------------------

@dataclass
class Model:
    name: str
    path: Path
    layer: str
    materialized: str = "table"
    depends_on: list[str] = field(default_factory=list)
    description: str = ""
    partition_column: str | None = None
    lookback_days: int = 3
    indexes: list[list[str]] = field(default_factory=list)
    tags: list[str] = field(default_factory=list)
    body: str = ""

    @property
    def sloc(self) -> int:
        return len([l for l in self.body.splitlines() if l.strip() and not l.strip().startswith("--")])


def parse_model(path: Path) -> Model:
    text = path.read_text(encoding="utf-8")
    meta: dict[str, list[str]] = {}
    body_lines: list[str] = []
    in_header = True

    for line in text.splitlines():
        if in_header:
            if not line.strip():
                continue
            m = HEADER_RE.match(line)
            if m and line.strip().startswith("--"):
                meta.setdefault(m.group(1), []).append(m.group(2))
                continue
            in_header = False
        body_lines.append(line)

    def one(key: str, default: str = "") -> str:
        return meta.get(key, [default])[0]

    layer = path.parent.name if path.parent.name != "sql" else "root"
    name = one("model")
    if not name:
        raise ModelError(f"{path.name}: missing `-- model:` header")
    if name != path.stem:
        raise ModelError(f"{path.name}: header name '{name}' does not match filename")

    materialized = one("materialized", "table")
    if materialized not in VALID_MATERIALIZATIONS:
        raise ModelError(f"{name}: unknown materialization '{materialized}'")

    deps: list[str] = []
    for raw in meta.get("depends_on", []):
        deps.extend(d.strip() for d in raw.split(",") if d.strip())

    indexes = [[c.strip() for c in raw.split(",") if c.strip()] for raw in meta.get("index", [])]
    tags = [t.strip() for raw in meta.get("tags", []) for t in raw.split(",") if t.strip()]

    model = Model(
        name=name,
        path=path,
        layer=layer,
        materialized=materialized,
        depends_on=deps,
        description=one("description"),
        partition_column=one("partition_column") or None,
        lookback_days=int(one("lookback_days", "3")),
        indexes=indexes,
        tags=tags,
        body="\n".join(body_lines).strip().rstrip(";"),
    )
    if model.materialized == "incremental" and not model.partition_column:
        raise ModelError(f"{name}: incremental models require `-- partition_column:`")
    return model


def discover_models(dirs=None) -> dict[str, Model]:
    models: dict[str, Model] = {}
    for directory in (dirs or MODEL_DIRS):
        for path in sorted(Path(directory).glob("*.sql")):
            model = parse_model(path)
            if model.name in models:
                raise ModelError(f"duplicate model name '{model.name}'")
            models[model.name] = model
    return models


# --------------------------------------------------------------------------
# DAG
# --------------------------------------------------------------------------

def build_graph(models: dict[str, Model]) -> dict[str, list[str]]:
    """Model -> its upstream model dependencies (raw source tables dropped)."""
    return {name: [d for d in m.depends_on if d in models] for name, m in models.items()}


def topological_order(models: dict[str, Model]) -> list[str]:
    """Kahn's algorithm, ties broken alphabetically so runs are reproducible."""
    graph = build_graph(models)
    indegree = {n: len(deps) for n, deps in graph.items()}
    dependents: dict[str, list[str]] = {n: [] for n in graph}
    for node, deps in graph.items():
        for d in deps:
            dependents[d].append(node)

    ready = sorted(n for n, deg in indegree.items() if deg == 0)
    order: list[str] = []
    while ready:
        node = ready.pop(0)
        order.append(node)
        for child in dependents[node]:
            indegree[child] -= 1
            if indegree[child] == 0:
                ready.append(child)
                ready.sort()

    if len(order) != len(graph):
        stuck = sorted(set(graph) - set(order))
        raise ModelError(f"dependency cycle involving: {', '.join(stuck)}")
    return order


def upstream_closure(models: dict[str, Model], targets: list[str]) -> set[str]:
    graph = build_graph(models)
    seen: set[str] = set()
    stack = list(targets)
    while stack:
        node = stack.pop()
        if node in seen or node not in graph:
            continue
        seen.add(node)
        stack.extend(graph[node])
    return seen


def missing_sources(conn: sqlite3.Connection, models: dict[str, Model]) -> list[str]:
    declared = set(models)
    sources = {d for m in models.values() for d in m.depends_on if d not in declared}
    return sorted(s for s in sources if not table_exists(conn, s))


# --------------------------------------------------------------------------
# Templating
# --------------------------------------------------------------------------

def render(model: Model, *, is_incremental: bool, cutoff: str | None = None) -> str:
    """Resolve `{{ this }}`, `{{ incremental_cutoff }}` and the incremental block.

    A full refresh strips the `{% if is_incremental %}` block entirely; an
    incremental run keeps its contents. This is the same contract dbt exposes,
    reduced to the two features these models actually use.
    """
    sql = model.body
    if is_incremental:
        sql = INCREMENTAL_BLOCK_RE.sub(lambda m: m.group(1), sql)
    else:
        sql = INCREMENTAL_BLOCK_RE.sub("", sql)

    sql = sql.replace("{{ this }}", model.name)
    if "{{ incremental_cutoff }}" in sql:
        if is_incremental and cutoff is None:
            raise ModelError(f"{model.name}: incremental cutoff requested but not available")
        sql = sql.replace("{{ incremental_cutoff }}", f"'{cutoff}'" if cutoff else "''")

    leftover = re.search(r"\{\{.*?\}\}|\{%.*?%\}", sql)
    if leftover:
        raise ModelError(f"{model.name}: unresolved template token {leftover.group(0)!r}")
    return sql.strip()


# --------------------------------------------------------------------------
# Execution
# --------------------------------------------------------------------------

@dataclass
class ModelResult:
    model: str
    layer: str
    materialization: str
    strategy: str
    status: str
    rows_after: int
    rows_written: int
    duration_ms: float
    message: str = ""


def _apply_indexes(conn: sqlite3.Connection, model: Model) -> None:
    for i, cols in enumerate(model.indexes):
        name = f"idx_{model.name}_{i}"
        conn.execute(f"DROP INDEX IF EXISTS {name}")
        conn.execute(f"CREATE INDEX {name} ON {model.name} ({', '.join(cols)})")


def _drop_relation(conn: sqlite3.Connection, name: str) -> None:
    kind = relation_type(conn, name)
    if kind == "view":
        conn.execute(f"DROP VIEW IF EXISTS {name}")
    elif kind == "table":
        conn.execute(f"DROP TABLE IF EXISTS {name}")


def _full_build(conn: sqlite3.Connection, model: Model) -> int:
    sql = render(model, is_incremental=False)
    _drop_relation(conn, model.name)
    if model.materialized == "view":
        conn.execute(f"CREATE VIEW {model.name} AS\n{sql}")
        return row_count(conn, model.name)
    conn.execute(f"CREATE TABLE {model.name} AS\n{sql}")
    _apply_indexes(conn, model)
    conn.execute(f"ANALYZE {model.name}")
    return row_count(conn, model.name)


def _incremental_build(conn: sqlite3.Connection, model: Model) -> tuple[int, int, str]:
    """Delete+insert on a partition column, with a lookback for late arrivals.

    The lookback is the whole point. Events land minutes to days after they
    happen, so `WHERE ts > max(ts)` silently drops every late row. Re-processing
    a trailing window and deleting it first makes the run idempotent: running it
    twice, or running it after a backfill, converges on the same table.
    """
    watermark = conn.execute(
        f"SELECT MAX({model.partition_column}) AS w FROM {model.name}"
    ).fetchone()["w"]
    if watermark is None:
        return _full_build(conn, model), 0, "first-load"

    cutoff = conn.execute(
        "SELECT datetime(?, ?) AS c", (watermark, f"-{model.lookback_days} days")
    ).fetchone()["c"]

    deleted = conn.execute(
        f"DELETE FROM {model.name} WHERE {model.partition_column} >= ?", (cutoff,)
    ).rowcount
    sql = render(model, is_incremental=True, cutoff=cutoff)
    inserted = conn.execute(f"INSERT INTO {model.name}\n{sql}").rowcount
    conn.execute(f"ANALYZE {model.name}")
    return row_count(conn, model.name), inserted, f"delete+insert >= {cutoff} (-{deleted:,} rows)"


def run_models(
    conn: sqlite3.Connection,
    models: dict[str, Model] | None = None,
    *,
    select: list[str] | None = None,
    full_refresh: bool = False,
    verbose: bool = True,
    log: bool = True,
) -> list[ModelResult]:
    models = models or discover_models()
    order = topological_order(models)

    if select:
        wanted = upstream_closure(models, select)
        order = [n for n in order if n in wanted]

    blocked = missing_sources(conn, models)
    if blocked:
        raise ModelError(
            "missing source tables: " + ", ".join(blocked) + " -- run `python -m analytics seed` first"
        )

    conn.executescript(RUN_LOG_DDL)
    run_id = uuid.uuid4().hex[:12]
    started_at = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
    results: list[ModelResult] = []

    if verbose:
        print(f"\nrun {run_id}  |  {len(order)} models  |  "
              f"{'full refresh' if full_refresh else 'incremental where declared'}")
        print("-" * 78)

    for name in order:
        model = models[name]
        t0 = time.perf_counter()
        strategy = model.materialized
        written = 0
        try:
            if model.materialized == "incremental" and not full_refresh and table_exists(conn, name):
                rows, written, note = _incremental_build(conn, model)
                strategy = f"incremental ({note})"
            else:
                rows = _full_build(conn, model)
                written = rows
                strategy = "view" if model.materialized == "view" else "create-or-replace"
            status = "success"
            message = ""
        except sqlite3.Error as exc:
            rows = 0
            status = "error"
            message = str(exc)

        elapsed = (time.perf_counter() - t0) * 1000
        result = ModelResult(name, model.layer, model.materialized, strategy,
                             status, rows, written, elapsed, message)
        results.append(result)
        # The equivalence check builds the same model twice on purpose. Logging
        # those runs would make them the "latest run" and hide the real build.
        if log:
            conn.execute(
                "INSERT INTO _run_log VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                (run_id, started_at, name, model.layer, model.materialized, strategy,
                 status, rows, written, elapsed, message),
            )
        conn.commit()

        if verbose:
            mark = "ok  " if status == "success" else "FAIL"
            print(f"  {mark} {name:<32} {rows:>9,} rows  {elapsed:>8.1f} ms  {model.materialized}")
            if status == "error":
                print(f"       {message}")

        if status == "error":
            raise ModelError(f"{name} failed: {message}")

    if verbose:
        total = sum(r.duration_ms for r in results)
        print("-" * 78)
        print(f"  {len(results)} models built in {total / 1000:.2f}s")
    return results


def verify_incremental(conn: sqlite3.Connection, verbose: bool = True) -> list[dict]:
    """Prove the incremental path lands on exactly the same rows as a full rebuild.

    An incremental model is only worth having if it is *equivalent* to the
    expensive thing it replaces. Checksumming both is the only way to say that
    without hand-waving: build the model incrementally, build it again from
    scratch, and compare an order-independent content hash of the two results.
    """
    from .db import checksum, row_count

    models = discover_models()
    checks: list[dict] = []
    conn.executescript(VERIFICATION_DDL)
    conn.execute("DELETE FROM _verification")

    if verbose:
        print("\nincremental equivalence check")
        print("-" * 78)

    for model in models.values():
        if model.materialized != "incremental":
            continue

        run_models(conn, models, select=[model.name], full_refresh=False, verbose=False, log=False)
        incr_sum, incr_rows = checksum(conn, model.name), row_count(conn, model.name)

        run_models(conn, models, select=[model.name], full_refresh=True, verbose=False, log=False)
        full_sum, full_rows = checksum(conn, model.name), row_count(conn, model.name)

        check = {
            "model": model.name,
            "incremental_rows": incr_rows,
            "incremental_checksum": incr_sum,
            "full_refresh_rows": full_rows,
            "full_refresh_checksum": full_sum,
            "matches": incr_sum == full_sum and incr_rows == full_rows,
        }
        checks.append(check)
        conn.execute(
            "INSERT INTO _verification VALUES (?,?,?,?,?,?,?)",
            (datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S"), model.name,
             incr_rows, incr_sum, full_rows, full_sum, int(check["matches"])),
        )
        conn.commit()

        if verbose:
            print(f"  {'MATCH ' if check['matches'] else 'DIFFER'} {model.name}")
            print(f"          incremental  {incr_rows:>9,} rows  {incr_sum}")
            print(f"          full refresh {full_rows:>9,} rows  {full_sum}")

    if verbose and checks:
        print("-" * 78)
        print("  incremental output is identical to a full rebuild"
              if all(c["matches"] for c in checks)
              else "  MISMATCH: the incremental strategy is not equivalent")
    return checks


def critical_path(models: dict[str, Model], results: list[ModelResult]) -> list[str]:
    """Longest-duration path through the DAG -- what to optimise first."""
    graph = build_graph(models)
    cost = {r.model: r.duration_ms for r in results}
    best: dict[str, tuple[float, list[str]]] = {}
    for name in topological_order(models):
        if name not in cost:
            continue
        upstream = [(best[d][0], best[d][1]) for d in graph[name] if d in best]
        base_time, base_path = max(upstream, default=(0.0, []))
        best[name] = (base_time + cost[name], base_path + [name])
    if not best:
        return []
    return max(best.values(), key=lambda x: x[0])[1]


def lineage_payload(models: dict[str, Model]) -> dict:
    graph = build_graph(models)
    return {
        "nodes": [
            {
                "name": m.name,
                "layer": m.layer,
                "materialized": m.materialized,
                "description": m.description,
                "sloc": m.sloc,
                "depends_on": graph[m.name],
                "sources": [d for d in m.depends_on if d not in models],
                "sql": m.path.read_text(encoding="utf-8"),
                "path": str(m.path.relative_to(SQL_DIR.parent)).replace("\\", "/"),
            }
            for m in models.values()
        ],
        "order": topological_order(models),
    }

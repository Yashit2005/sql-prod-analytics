"""Query performance harness: plan, time, drop the index, time again.

Claiming an index "made the query faster" is worthless without the number, and
the number is worthless without the plan that explains it. This module runs each
benchmark twice -- once with its supporting index in place, once with the index
dropped -- captures `EXPLAIN QUERY PLAN` in both states, and reports the median
of several runs.

Two honest caveats, stated up front because they change how the numbers should
be read:

*   All timings are **warm cache**. The database file has just been built and
    SQLite's page cache is populated, so these measure CPU and access-path cost,
    not disk. Cold-cache speedups on a real warehouse are usually larger.
*   The numbers come from **this machine**, single-threaded, on SQLite. They are
    a demonstration of access-path selection, not a benchmark of anything else.
"""

from __future__ import annotations

import sqlite3
import statistics
import time
from dataclasses import dataclass, field

SETUP = [
    # A narrow (user, date) table is the shape a rolling-window active-user
    # query actually needs. Building it once here keeps the benchmark about the
    # access path rather than about re-deriving DISTINCT every run.
    "DROP TABLE IF EXISTS bench_daily_active",
    """CREATE TABLE bench_daily_active AS
       SELECT DISTINCT event_date, user_id FROM fct_events""",
]


@dataclass
class Benchmark:
    name: str
    question: str
    sql: str
    index_name: str
    index_ddl: str
    # Tables whose indexes are removed for the "without index" arm. Without
    # this, the comparison is a lie: several of these tables already carry an
    # index declared by their own model, so dropping only the benchmark's index
    # leaves the planner a perfectly good alternative and the measured speedup
    # collapses to noise.
    suppress_tables: list[str] = field(default_factory=list)
    note: str = ""


BENCHMARKS: list[Benchmark] = [
    Benchmark(
        name="rolling_28_day_actives",
        question="How many users were active in the trailing 28 days, for every day in the series?",
        sql="""
            SELECT d.date_day,
                   COUNT(DISTINCT a.user_id) AS mau
            FROM dim_date d
            LEFT JOIN bench_daily_active a
                   ON a.event_date <= d.date_day
                  AND a.event_date >  DATE(d.date_day, '-28 day')
            GROUP BY d.date_day
        """,
        index_name="idx_bench_daily_active_date",
        index_ddl="CREATE INDEX idx_bench_daily_active_date ON bench_daily_active (event_date, user_id)",
        suppress_tables=["bench_daily_active"],
        note="A range join has to find a contiguous slice of the right-hand table for every row on "
             "the left. With an index on the join column that slice is a seek plus a walk; without "
             "one it is a full scan of the whole table, repeated once per day in the series.",
    ),
    Benchmark(
        name="point_in_time_scd2_join",
        question="Which plan was each user on at the moment they placed each order?",
        sql="""
            SELECT o.order_id, o.user_id, o.order_ts, p.plan
            FROM stg_orders o
            LEFT JOIN dim_user_plan_scd2 p
                   ON p.user_id   = o.user_id
                  AND o.order_ts >= p.valid_from
                  AND o.order_ts  < p.valid_to
        """,
        index_name="idx_scd2_bench",
        index_ddl="CREATE INDEX idx_scd2_bench ON dim_user_plan_scd2 (user_id, valid_from, valid_to)",
        suppress_tables=["dim_user_plan_scd2"],
        note="The negative result, kept because it is the more useful one. The declared index "
             "buys almost nothing here -- and the plan says why: with no index available SQLite "
             "builds an AUTOMATIC COVERING INDEX on the fly, because the dimension is small "
             "enough that constructing a transient index costs less than scanning it once per "
             "order. The lesson is not that indexes do not matter, it is that an index on a small "
             "dimension is often already being built for you, and the place to spend the write "
             "cost is the large table on the other side of the join.",
    ),
    Benchmark(
        name="single_user_event_history",
        question="Pull one user's full event history, newest first -- the query behind every support ticket.",
        sql="""
            SELECT event_id, event_ts, event_name, session_id
            FROM fct_events
            WHERE user_id = 'u_004242'
            ORDER BY event_ts DESC
        """,
        index_name="idx_fct_events_bench_user",
        index_ddl="CREATE INDEX idx_fct_events_bench_user ON fct_events (user_id, event_ts)",
        suppress_tables=["fct_events"],
        note="The selective-lookup case. One user is a few dozen rows out of six hundred thousand, "
             "so the index turns a full table scan into a seek -- and because the index is already "
             "ordered by event_ts, the ORDER BY becomes free rather than a sort.",
    ),
    Benchmark(
        name="funnel_step_counts_by_month",
        question="How many sessions hit each funnel step, by month?",
        sql="""
            SELECT event_month, event_name, COUNT(DISTINCT session_id) AS sessions
            FROM fct_events
            WHERE event_name IN ('app_open', 'view_item', 'add_to_cart',
                                 'start_checkout', 'purchase')
            GROUP BY event_month, event_name
        """,
        index_name="idx_fct_events_bench_funnel",
        index_ddl="CREATE INDEX idx_fct_events_bench_funnel ON fct_events (event_name, event_month, session_id)",
        suppress_tables=["fct_events"],
        note="A covering index: every column the query touches is in the index, so SQLite answers "
             "it without reading the table at all. That is usually a bigger win than the seek, and "
             "it is the reason column order in a composite index is a design decision.",
    ),
]


@dataclass
class BenchmarkResult:
    name: str
    question: str
    note: str
    rows: int
    with_index_ms: float
    without_index_ms: float
    speedup: float
    plan_with_index: list[str] = field(default_factory=list)
    plan_without_index: list[str] = field(default_factory=list)
    index_ddl: str = ""


def _indexes_on(conn: sqlite3.Connection, tables: list[str]) -> list[tuple[str, str]]:
    """(name, ddl) of every explicitly created index on the given tables."""
    if not tables:
        return []
    placeholders = ",".join("?" * len(tables))
    rows = conn.execute(
        f"""SELECT name, sql FROM sqlite_master
            WHERE type = 'index' AND tbl_name IN ({placeholders}) AND sql IS NOT NULL""",
        tables,
    ).fetchall()
    return [(r["name"], r["sql"]) for r in rows]


def _analyze(conn: sqlite3.Connection, tables: list[str]) -> None:
    """Refresh planner statistics for just these tables.

    A bare `ANALYZE` re-reads every index in the database, which on a table of
    this size costs far more than the queries being measured.
    """
    for table in tables:
        conn.execute(f"ANALYZE {table}")


def _explain(conn: sqlite3.Connection, sql: str) -> list[str]:
    return [row["detail"] for row in conn.execute("EXPLAIN QUERY PLAN " + sql)]


def _time(conn: sqlite3.Connection, sql: str, repeats: int) -> tuple[float, int]:
    conn.execute(sql).fetchall()                    # warm the cache, discard
    timings = []
    rows = 0
    for _ in range(repeats):
        t0 = time.perf_counter()
        rows = len(conn.execute(sql).fetchall())
        timings.append((time.perf_counter() - t0) * 1000)
    return statistics.median(timings), rows


def run(conn: sqlite3.Connection, repeats: int = 3, verbose: bool = True) -> list[BenchmarkResult]:
    for stmt in SETUP:
        conn.execute(stmt)
    conn.commit()

    results: list[BenchmarkResult] = []
    if verbose:
        print(f"\nquery profile  |  median of {repeats} runs, warm cache")
        print("-" * 78)

    for bench in BENCHMARKS:
        # Take every model-declared index on the tables under test out of play,
        # remembering their DDL so they can be put back exactly as they were.
        original = _indexes_on(conn, bench.suppress_tables)
        for name, _ in original:
            conn.execute(f"DROP INDEX IF EXISTS {name}")

        conn.execute(f"DROP INDEX IF EXISTS {bench.index_name}")
        conn.execute(bench.index_ddl)
        _analyze(conn, bench.suppress_tables)
        with_ms, rows = _time(conn, bench.sql, repeats)
        plan_with = _explain(conn, bench.sql)

        conn.execute(f"DROP INDEX IF EXISTS {bench.index_name}")
        _analyze(conn, bench.suppress_tables)
        without_ms, _ = _time(conn, bench.sql, repeats)
        plan_without = _explain(conn, bench.sql)

        # Put the warehouse back exactly as the build left it. A profiling run
        # must not be a side effect that changes what the next command measures.
        for _, ddl in original:
            conn.execute(ddl)
        _analyze(conn, bench.suppress_tables)
        conn.commit()

        result = BenchmarkResult(
            name=bench.name,
            question=bench.question,
            note=bench.note,
            rows=rows,
            with_index_ms=round(with_ms, 3),
            without_index_ms=round(without_ms, 3),
            speedup=round(without_ms / with_ms, 2) if with_ms > 0 else 0.0,
            plan_with_index=plan_with,
            plan_without_index=plan_without,
            index_ddl=bench.index_ddl,
        )
        results.append(result)

        if verbose:
            print(f"  {bench.name}")
            print(f"      with index    {with_ms:>9.2f} ms   {plan_with[0][:56]}")
            print(f"      without index {without_ms:>9.2f} ms   {plan_without[0][:56]}")
            print(f"      speedup       {result.speedup:>9.2f}x   ({rows:,} rows returned)")

    if verbose:
        print("-" * 78)
    return results

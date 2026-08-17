"""Exports everything the static dashboard needs into one JSON file.

The dashboard under `docs/` has no build step and no backend: it is three files
and a payload. That constraint is deliberate. It means the page cannot invent a
number -- every value it renders was produced by a model in `sql/`, a test in
`sql/tests/`, or the profiler, and this module is the only place where the two
sides meet.

Aggregates that the page would otherwise have to compute in JavaScript are
computed here, in SQL, so that the browser is a renderer and nothing more.
"""

from __future__ import annotations

import json
import sqlite3
import sys
from datetime import datetime, timezone

from . import profile as profile_module
from . import quality, runner
from .config import DB_PATH, DOCS_DATA_DIR, RANDOM_SEED, SIM_END, SIM_START, ensure_dirs


def _rows(conn: sqlite3.Connection, sql: str, params: tuple = ()) -> list[dict]:
    return [dict(r) for r in conn.execute(sql, params)]


def _one(conn: sqlite3.Connection, sql: str, params: tuple = ()) -> dict:
    row = conn.execute(sql, params).fetchone()
    return dict(row) if row else {}


# --------------------------------------------------------------------------
# Aggregations for the page
# --------------------------------------------------------------------------

HEADLINE_SQL = """
SELECT
    (SELECT COUNT(*) FROM dim_user)                                     AS users,
    (SELECT COUNT(*) FROM fct_events)                                   AS events,
    (SELECT COUNT(*) FROM fct_sessions)                                 AS sessions,
    (SELECT COUNT(*) FROM fct_orders)                                   AS orders,
    (SELECT ROUND(SUM(net_usd_cents) / 100.0, 2) FROM fct_orders)       AS net_revenue_usd,
    (SELECT ROUND(closing_mrr_cents / 100.0, 2) FROM mart_mrr_movement
      ORDER BY month_start DESC LIMIT 1)                                AS latest_mrr_usd,
    (SELECT paying_users FROM mart_mrr_movement
      ORDER BY month_start DESC LIMIT 1)                                AS paying_users,
    (SELECT MIN(event_date) FROM fct_events)                            AS first_date,
    (SELECT MAX(event_date) FROM fct_events)                            AS last_date,
    (SELECT COUNT(DISTINCT event_name) FROM fct_events)                 AS distinct_event_names
"""

# Average retention by month offset across every cohort that has actually had
# the chance to reach that offset. Averaging the censored cells in would drag
# the curve to zero for no reason other than the calendar.
RETENTION_CURVE_SQL = """
SELECT
    month_number,
    COUNT(*)                                                AS cohorts_contributing,
    SUM(cohort_users)                                       AS users_in_scope,
    SUM(retained_users)                                     AS retained_users,
    ROUND(100.0 * SUM(retained_users) / SUM(cohort_users), 2) AS retention_pct
FROM mart_cohort_retention
WHERE is_observable = 1
GROUP BY month_number
ORDER BY month_number
"""

RFM_SQL = """
SELECT
    segment,
    COUNT(*)                                                        AS users,
    ROUND(AVG(recency_days), 1)                                     AS avg_recency_days,
    ROUND(AVG(frequency), 2)                                        AS avg_frequency,
    ROUND(AVG(monetary_cents) / 100.0, 2)                           AS avg_monetary_usd,
    ROUND(SUM(monetary_cents) / 100.0, 2)                           AS total_monetary_usd,
    ROUND(100.0 * SUM(monetary_cents)
          / (SELECT SUM(monetary_cents) FROM mart_rfm_segments), 2) AS pct_of_revenue
FROM mart_rfm_segments
GROUP BY segment
ORDER BY total_monetary_usd DESC
"""

# Channel economics rolled up over mature cohorts only. An immature cohort has
# not finished its 90-day revenue window, so including it would understate the
# channels that happen to have acquired recently.
CHANNEL_SQL = """
SELECT
    acquisition_channel,
    channel_group,
    SUM(users_acquired)                                             AS users_acquired,
    SUM(spend_cents)                                                AS spend_cents,
    SUM(revenue_90d_cents)                                          AS revenue_90d_cents,
    SUM(purchasers_90d)                                             AS purchasers_90d,
    CASE WHEN SUM(spend_cents) > 0
         THEN ROUND(SUM(spend_cents) / 100.0 / SUM(users_acquired), 2) END      AS cac_usd,
    ROUND(SUM(revenue_90d_cents) / 100.0 / SUM(users_acquired), 2)              AS revenue_per_user_90d_usd,
    CASE WHEN SUM(spend_cents) > 0
         THEN ROUND(1.0 * SUM(revenue_90d_cents) / SUM(spend_cents), 3) END     AS roas_90d,
    ROUND(100.0 * SUM(purchasers_90d) / SUM(users_acquired), 2)                 AS purchase_rate_90d_pct
FROM mart_channel_performance
WHERE cohort_is_mature = 1
GROUP BY acquisition_channel, channel_group
ORDER BY users_acquired DESC
"""

WAREHOUSE_SIZE_SQL = """
SELECT name, type FROM sqlite_master
WHERE type IN ('table', 'view')
  AND name NOT LIKE 'sqlite_%'
  AND name NOT LIKE '\\_%' ESCAPE '\\'
  AND name NOT LIKE 'bench_%'
ORDER BY name
"""


def _table_sizes(conn: sqlite3.Connection) -> list[dict]:
    out = []
    for row in _rows(conn, WAREHOUSE_SIZE_SQL):
        n = conn.execute(f"SELECT COUNT(*) AS n FROM {row['name']}").fetchone()["n"]
        layer = ("raw" if row["name"].startswith("raw_")
                 else "staging" if row["name"].startswith("stg_")
                 else "core" if row["name"].startswith(("dim_", "fct_"))
                 else "analytics")
        out.append({"name": row["name"], "type": row["type"], "layer": layer, "rows": n})
    return out


def _latest_run(conn: sqlite3.Connection) -> list[dict]:
    return _rows(conn, """
        SELECT model, layer, materialization, strategy, status, rows_after, duration_ms
        FROM _run_log
        WHERE run_id = (SELECT run_id FROM _run_log ORDER BY rowid DESC LIMIT 1)
        ORDER BY rowid
    """)


def _latest_tests(conn: sqlite3.Connection) -> list[dict]:
    return _rows(conn, """
        SELECT test_name, model, severity, status, failing_rows, duration_ms, description
        FROM _test_results
        WHERE run_id = (SELECT run_id FROM _test_results ORDER BY rowid DESC LIMIT 1)
        ORDER BY
            CASE status WHEN 'fail' THEN 0 WHEN 'error' THEN 0 WHEN 'warn' THEN 1 ELSE 2 END,
            test_name
    """)


# --------------------------------------------------------------------------

def export(conn: sqlite3.Connection, verbose: bool = True) -> dict:
    ensure_dirs()
    models = runner.discover_models()

    run_log = _latest_run(conn)
    if not run_log:
        raise RuntimeError("no build recorded -- run `python -m analytics build` first")

    tests = _latest_tests(conn)
    if not tests:
        tests = [
            {
                "test_name": r.name, "model": r.model, "severity": r.severity,
                "status": r.status, "failing_rows": r.failing_rows,
                "duration_ms": r.duration_ms, "description": r.description,
            }
            for r in quality.run_tests(conn, verbose=False)
        ]

    verification = _rows(conn, "SELECT * FROM _verification") if _has(conn, "_verification") else []
    if not verification:
        verification = runner.verify_incremental(conn, verbose=False)

    benchmarks = [b.__dict__ for b in profile_module.run(conn, repeats=5, verbose=False)]

    payload = {
        "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%SZ"),
        "meta": {
            "engine": f"SQLite {sqlite3.sqlite_version}",
            "python": sys.version.split()[0],
            "random_seed": RANDOM_SEED,
            "simulation_start": SIM_START,
            "simulation_end": SIM_END,
            "database_mb": round(DB_PATH.stat().st_size / 1_048_576, 1) if DB_PATH.exists() else None,
            "model_count": len(models),
            "test_count": len(tests),
        },
        "headline": _one(conn, HEADLINE_SQL),
        "tables": _table_sizes(conn),
        "lineage": runner.lineage_payload(models),
        "run": {
            "models": run_log,
            "total_ms": round(sum(r["duration_ms"] for r in run_log), 1),
            "critical_path": runner.critical_path(
                models,
                [runner.ModelResult(r["model"], r["layer"], r["materialization"], r["strategy"],
                                    r["status"], r["rows_after"], 0, r["duration_ms"])
                 for r in run_log],
            ),
        },
        "tests": tests,
        "test_summary": {
            "total": len(tests),
            "passed": sum(1 for t in tests if t["status"] == "pass"),
            "warned": sum(1 for t in tests if t["status"] == "warn"),
            "failed": sum(1 for t in tests if t["status"] in {"fail", "error"}),
        },
        "verification": verification,
        "benchmarks": benchmarks,
        "metrics": {
            "cohort_retention": _rows(conn, """
                SELECT cohort_month, cohort_users, month_number, retained_users,
                       retention_pct, is_observable
                FROM mart_cohort_retention ORDER BY cohort_month, month_number
            """),
            "retention_curve": _rows(conn, RETENTION_CURVE_SQL),
            "funnel": _rows(conn, """
                SELECT segment, step_number, step_name, sessions_reached,
                       step_conversion_pct, cumulative_conversion_pct, sessions_lost
                FROM mart_funnel ORDER BY segment, step_number
            """),
            "mrr": _rows(conn, """
                SELECT month_start,
                       ROUND(opening_mrr_cents      / 100.0, 2) AS opening_usd,
                       ROUND(new_mrr_cents          / 100.0, 2) AS new_usd,
                       ROUND(expansion_mrr_cents    / 100.0, 2) AS expansion_usd,
                       ROUND(reactivation_mrr_cents / 100.0, 2) AS reactivation_usd,
                       ROUND(contraction_mrr_cents  / 100.0, 2) AS contraction_usd,
                       ROUND(churned_mrr_cents      / 100.0, 2) AS churn_usd,
                       ROUND(closing_mrr_cents      / 100.0, 2) AS closing_usd,
                       reconciliation_gap_cents, paying_users, new_customers,
                       churned_customers, net_revenue_retention_pct, quick_ratio
                FROM mart_mrr_movement ORDER BY month_start
            """),
            "engagement": _rows(conn, """
                SELECT date_day, dau, wau, mau, sessions, dau_over_mau, dau_7d_avg,
                       mau_window_complete
                FROM mart_engagement_daily ORDER BY date_day
            """),
            "features": _rows(conn, """
                SELECT week_start, feature, adopters, weekly_active_users,
                       adoption_rate_pct, weeks_since_launch
                FROM mart_feature_adoption ORDER BY feature, week_start
            """),
            "channels": _rows(conn, CHANNEL_SQL),
            "rfm": _rows(conn, RFM_SQL),
            "experiment": _rows(conn, "SELECT * FROM mart_experiment_readout"),
        },
    }

    DOCS_DATA_DIR.mkdir(parents=True, exist_ok=True)
    out = DOCS_DATA_DIR / "warehouse.json"
    out.write_text(json.dumps(payload, indent=1, default=str), encoding="utf-8")

    if verbose:
        print(f"\nexported {out.relative_to(DOCS_DATA_DIR.parent.parent)} "
              f"({out.stat().st_size / 1024:.0f} KB)")
        print(f"  {payload['meta']['model_count']} models, "
              f"{payload['test_summary']['passed']}/{payload['test_summary']['total']} tests passing, "
              f"{len(benchmarks)} benchmarks")
    return payload


def _has(conn: sqlite3.Connection, table: str) -> bool:
    return conn.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (table,)
    ).fetchone() is not None

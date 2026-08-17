"""The test runner.

One convention, borrowed from dbt because it is the right one: **a test is a
query that selects the rows which should not exist.** It passes when it returns
nothing. That makes every test self-documenting -- a failure hands you the
offending rows directly instead of a boolean -- and it means a test is written
in the same language as the thing it is testing, so there is no second system to
keep in sync.

Severity is part of the contract. `error` fails the build; `warn` is recorded,
printed and surfaced on the dashboard but does not stop the pipeline. A suite
where everything is fatal gets muted the first time a warning-level condition
fires at 3am, so the distinction is load-bearing.
"""

from __future__ import annotations

import json
import re
import sqlite3
import time
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

from .config import TEST_DIR

HEADER_RE = re.compile(r"^\s*--\s*([a-z_]+)\s*:\s*(.*?)\s*$")

TEST_RESULTS_DDL = """
CREATE TABLE IF NOT EXISTS _test_results (
    run_id       TEXT,
    run_at       TEXT,
    test_name    TEXT,
    model        TEXT,
    severity     TEXT,
    status       TEXT,
    failing_rows INTEGER,
    duration_ms  REAL,
    sample       TEXT,
    description  TEXT
);
"""


@dataclass
class Test:
    name: str
    path: Path
    model: str
    severity: str
    description: str
    sql: str


@dataclass
class TestResult:
    name: str
    model: str
    severity: str
    status: str            # pass | fail | warn | error
    failing_rows: int
    duration_ms: float
    sample: list[dict]
    description: str


def parse_test(path: Path) -> Test:
    text = path.read_text(encoding="utf-8")
    meta: dict[str, str] = {}
    body: list[str] = []
    in_header = True
    for line in text.splitlines():
        if in_header:
            if not line.strip():
                continue
            m = HEADER_RE.match(line)
            if m and line.strip().startswith("--"):
                meta.setdefault(m.group(1), m.group(2))
                continue
            in_header = False
        body.append(line)

    name = meta.get("test", path.stem)
    severity = meta.get("severity", "error").lower()
    if severity not in {"error", "warn"}:
        raise ValueError(f"{path.name}: severity must be 'error' or 'warn'")
    return Test(
        name=name,
        path=path,
        model=meta.get("model", ""),
        severity=severity,
        description=meta.get("description", ""),
        sql=("\n".join(body)).strip().rstrip(";"),
    )


def discover_tests(directory: Path | None = None) -> list[Test]:
    return [parse_test(p) for p in sorted(Path(directory or TEST_DIR).glob("*.sql"))]


def run_tests(
    conn: sqlite3.Connection,
    tests: list[Test] | None = None,
    *,
    sample_rows: int = 5,
    verbose: bool = True,
) -> list[TestResult]:
    tests = tests if tests is not None else discover_tests()
    conn.executescript(TEST_RESULTS_DDL)
    run_id = uuid.uuid4().hex[:12]
    run_at = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
    results: list[TestResult] = []

    if verbose:
        print(f"\ntests  |  {len(tests)} assertions")
        print("-" * 78)

    for test in tests:
        t0 = time.perf_counter()
        try:
            rows = conn.execute(test.sql).fetchall()
            failing = len(rows)
            sample = [dict(r) for r in rows[:sample_rows]]
            if failing == 0:
                status = "pass"
            else:
                status = "fail" if test.severity == "error" else "warn"
        except sqlite3.Error as exc:
            failing = -1
            sample = [{"sql_error": str(exc)}]
            status = "error"

        elapsed = (time.perf_counter() - t0) * 1000
        result = TestResult(test.name, test.model, test.severity, status,
                            failing, elapsed, sample, test.description)
        results.append(result)
        conn.execute(
            "INSERT INTO _test_results VALUES (?,?,?,?,?,?,?,?,?,?)",
            (run_id, run_at, test.name, test.model, test.severity, status,
             failing, elapsed, json.dumps(sample), test.description),
        )

        if verbose:
            mark = {"pass": "PASS", "warn": "WARN", "fail": "FAIL", "error": "ERR "}[status]
            detail = "" if failing <= 0 else f"  ({failing:,} offending rows)"
            print(f"  {mark} {test.name:<52} {elapsed:>7.1f} ms{detail}")
            if status in {"fail", "error"}:
                for row in sample[:3]:
                    print(f"        {row}")

    conn.commit()

    if verbose:
        summary = summarise(results)
        print("-" * 78)
        print(f"  {summary['passed']} passed, {summary['warned']} warned, "
              f"{summary['failed']} failed  ({summary['total_ms']:.0f} ms)")
    return results


def summarise(results: list[TestResult]) -> dict:
    return {
        "total": len(results),
        "passed": sum(1 for r in results if r.status == "pass"),
        "warned": sum(1 for r in results if r.status == "warn"),
        "failed": sum(1 for r in results if r.status in {"fail", "error"}),
        "total_ms": sum(r.duration_ms for r in results),
    }


def has_blocking_failure(results: list[TestResult]) -> bool:
    return any(r.status in {"fail", "error"} for r in results)

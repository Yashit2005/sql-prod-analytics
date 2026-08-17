"""Command line entry point: `python -m analytics <command>`."""

from __future__ import annotations

import argparse
import sys
import time

from . import quality, runner
from .config import DB_PATH, RANDOM_SEED
from .db import connect


def cmd_seed(args) -> int:
    from . import seed as seed_module

    conn = connect()
    print(f"seeding raw layer into {DB_PATH}")
    t0 = time.perf_counter()
    seed_module.generate(conn, seed=args.seed)
    print(f"  done in {time.perf_counter() - t0:.1f}s")
    conn.close()
    return 0


def cmd_build(args) -> int:
    conn = connect()
    runner.run_models(conn, select=args.select, full_refresh=args.full_refresh)
    conn.close()
    return 0


def cmd_test(args) -> int:
    conn = connect()
    results = quality.run_tests(conn)
    conn.close()
    return 1 if quality.has_blocking_failure(results) else 0


def cmd_verify(args) -> int:
    conn = connect()
    checks = runner.verify_incremental(conn)
    conn.close()
    if not checks:
        print("no incremental models declared")
    return 0 if all(c["matches"] for c in checks) else 1


def cmd_profile(args) -> int:
    from . import profile as profile_module

    conn = connect()
    profile_module.run(conn, repeats=args.repeats)
    conn.close()
    return 0


def cmd_docs(args) -> int:
    from . import export_web

    conn = connect()
    export_web.export(conn)
    conn.close()
    return 0


def cmd_all(args) -> int:
    for step in (cmd_seed, cmd_build, cmd_test, cmd_verify, cmd_profile, cmd_docs):
        code = step(args)
        if code != 0 and step is cmd_test:
            print("\nbuild halted: a test with severity=error failed")
            return code
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="python -m analytics",
        description="Build and validate the product-analytics warehouse.",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("seed", help="regenerate the raw source tables")
    p.add_argument("--seed", type=int, default=RANDOM_SEED)
    p.set_defaults(func=cmd_seed)

    p = sub.add_parser("build", help="run the model DAG")
    p.add_argument("--select", nargs="*", help="build only these models and their upstream")
    p.add_argument("--full-refresh", action="store_true",
                   help="rebuild incremental models from scratch")
    p.set_defaults(func=cmd_build)

    p = sub.add_parser("test", help="run the data-quality suite")
    p.set_defaults(func=cmd_test)

    p = sub.add_parser("verify", help="checksum incremental output against a full rebuild")
    p.set_defaults(func=cmd_verify)

    p = sub.add_parser("profile", help="benchmark the heavy queries, with and without indexes")
    p.add_argument("--repeats", type=int, default=3)
    p.set_defaults(func=cmd_profile)

    p = sub.add_parser("docs", help="export the dashboard payload to docs/data/")
    p.set_defaults(func=cmd_docs)

    p = sub.add_parser("all", help="seed, build, test, profile and export in one go")
    p.add_argument("--seed", type=int, default=RANDOM_SEED)
    p.add_argument("--select", nargs="*", default=None)
    p.add_argument("--full-refresh", action="store_true")
    p.add_argument("--repeats", type=int, default=3)
    p.set_defaults(func=cmd_all)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())

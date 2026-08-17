"""Project-wide paths and constants.

Everything here is deliberately boring and importable from anywhere so that no
module has to guess where the warehouse lives.
"""

from __future__ import annotations

import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

SQL_DIR = ROOT / "sql"
MODEL_DIRS = [SQL_DIR / "staging", SQL_DIR / "marts" / "core", SQL_DIR / "marts" / "analytics"]
TEST_DIR = SQL_DIR / "tests"
OUTPUT_DIR = ROOT / "output"
DOCS_DATA_DIR = ROOT / "docs" / "data"

DB_PATH = Path(os.environ.get("WAREHOUSE_DB", ROOT / "output" / "warehouse.db"))

# Deterministic seed for the synthetic source data. Changing this changes every
# number in the README, so it is pinned rather than randomised per run.
RANDOM_SEED = 20240517

# Simulation window for the generated product.
SIM_START = "2024-01-01"
SIM_END = "2025-06-30"

# Sessionisation: a gap of this many minutes between two events from the same
# user starts a new session. 30 minutes is the GA-inherited industry default.
SESSION_GAP_MINUTES = 30

# Reporting currency. Source orders arrive in three currencies and are converted
# in staging using this static table; a real warehouse would join a daily rate
# feed, which is called out in the README as a known simplification.
FX_TO_USD = {"USD": 1.0, "EUR": 1.08, "GBP": 1.27}


def ensure_dirs() -> None:
    OUTPUT_DIR.mkdir(parents=True, exist_ok=True)
    DOCS_DATA_DIR.mkdir(parents=True, exist_ok=True)

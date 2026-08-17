# SQL Product Analytics Warehouse

A product-analytics warehouse built the way one is built in production: raw events land
dirty, a dependency graph of SQL models cleans and reshapes them, every model carries
assertions that fail the build when they break, and the incremental load is **proved**
equivalent to a full rebuild rather than assumed.

**[→ Interactive dashboard](https://yashit2005.github.io/sql-prod-analytics/)** — every number
and chart on that page comes from a model in `sql/`, a test in `sql/tests/`, or the query
profiler, exported by `analytics/export_web.py`. The page renders; it does not compute.

The whole thing runs on **SQLite with zero third-party dependencies**:

```bash
python -m analytics all
```

That seeds ~620k synthetic events, builds 21 models, runs 31 data-quality assertions,
checksums the incremental path against a full rebuild, benchmarks four queries with and
without their indexes, and writes the dashboard payload. It takes about a minute.

## What is actually here

| Piece | What it does |
|---|---|
| `analytics/runner.py` | Parses each model's header contract, topologically sorts the DAG, renders a two-feature template layer, materialises as view / table / incremental, records timings and row counts to `_run_log` |
| `analytics/quality.py` | Runs every `sql/tests/*.sql` assertion; a test passes when it returns **no rows**, and severity (`error` / `warn`) decides whether a failure stops the build |
| `analytics/profile.py` | Times each benchmark with its index and with every index on the table under test removed, capturing `EXPLAIN QUERY PLAN` in both states |
| `analytics/seed.py` | Generates the raw layer *with* the defects a real landing zone has — at-least-once redelivery, restated dimension rows, mixed currencies, dropped SDK fields, device clock skew |
| `sql/` | 21 models across staging → core → analytics, and 31 assertions |
| `docs/` | Static dashboard, no build step, no framework |

## The headline numbers

From the committed run (9,001 users, 612,820 events, 18 months of simulated history):

| | |
|---|---|
| Models in the DAG | 21, built in **27.5s** |
| Data-quality assertions | **31 / 31 passing** |
| Incremental vs full rebuild | **identical** — same row count, same order-independent content hash |
| Session-scoped funnel | 117,742 sessions open the app → **9.9%** reach purchase |
| Month-3 retention | **25.9%**, averaged only over cohorts old enough to have a month 3 |
| Net revenue retention | **96.1%** in the final month, quick ratio 2.3 |
| A/B readout | +5.6pp absolute (**+17.3% relative**), z = 3.73, p = 0.0002, 95% CI [2.7, 8.5]pp, SRM p = 0.66 |

## The pieces worth explaining

### A model declares its own contract

Every `.sql` file starts with a header the runner parses. Dependencies are **declared, not
inferred** — scraping table names out of query text breaks on CTEs, aliases and comments,
and a dependency you cannot see is a dependency you cannot order.

```sql
-- model: stg_events
-- materialized: incremental
-- depends_on: raw_events, stg_users
-- partition_column: event_ts
-- lookback_days: 3
-- index: user_id, event_ts
-- description: Deduplicated, typed event stream.
```

The runner topologically sorts with Kahn's algorithm, breaking ties alphabetically so a run
is reproducible, and refuses to start if the graph has a cycle. It also reports the
**critical path** — the longest chain of dependent work — because that is the only chain
where making a model faster makes the pipeline faster.

### Incremental loading, and why the lookback is the whole point

The event model does not rebuild 612k rows every run. It re-reads a trailing window, deletes
that same window from the target, and re-inserts it:

```sql
{% if is_incremental %}
AND DATETIME(event_ts) >= {{ incremental_cutoff }}
{% endif %}
```

`WHERE ts > max(ts)` is the version most people write first, and it silently drops every
event that arrives late — which, with a mobile SDK, is a lot of them. Re-processing a
3-day trailing window and deleting before inserting makes the run **idempotent**: running
it twice, or running it after a backfill, converges on the same table.

That claim is checkable rather than rhetorical. `python -m analytics verify` builds the
model incrementally, hashes it, rebuilds it from scratch, hashes it again, and compares.
The hash is order-independent — each row is digested separately and the digests are
XOR-folded — so it cannot be fooled by rows coming back in a different order.

### Tests are queries that select what should not exist

```sql
-- test: assert_mrr_waterfall_ties_out
-- severity: error
SELECT month_start, opening_mrr_cents, closing_mrr_cents, reconciliation_gap_cents
FROM mart_mrr_movement
WHERE reconciliation_gap_cents <> 0
```

A failure hands you the offending rows instead of a boolean. The 31 assertions cover
uniqueness at every declared grain, referential integrity, accepted value sets, range
bounds, and the invariants that matter more than any of those:

- **`assert_fct_orders_does_not_fan_out`** — `fct_orders` joins a type 2 dimension on a
  timestamp range. Both row count *and* summed revenue are reconciled against the staging
  table, because a fan-out with an offsetting filter can preserve one and break the other.
- **`assert_scd2_intervals_do_not_overlap`** — the failure mode that *causes* that fan-out,
  tested at its source.
- **`assert_sessionisation_respects_gap`** — both halves of the contract: no gap over 30
  minutes inside a session, and no session boundary at a gap of 30 minutes or less. Testing
  only the first half would pass a model that started a new session on every event.
- **`assert_dau_le_wau_le_mau`** — a nesting invariant whose violation produces a
  perfectly plausible-looking chart.

Severity is load-bearing. `error` stops the build; `warn` is recorded and surfaced. A suite
where everything is fatal is a suite that gets muted the first time it fires at 3am.

### The definitions, which are the actual work

The aggregation in each mart is rarely the interesting part. The definition underneath it is:

- **Cohort retention** is a triangle, not a rectangle. The newest cohort has not lived
  through month 12, so those cells are *censored, not zero*, and `is_observable` marks the
  ones that are real. Averaging censored cells in is how a retention curve gets dragged to
  zero by the calendar.
- **The funnel is session-scoped.** A user who browses Monday and buys Thursday is a
  drop-off and a partial funnel, not one smooth journey. A user-scoped funnel over a 7-day
  window answers a different question and returns a flattering number.
- **MRR movement reconciles.** Opening + new + expansion + reactivation + contraction +
  churn = closing, to the cent, every month — enforced by a test.
- **CAC/LTV uses equal windows and mature cohorts only.** Otherwise the oldest cohort always
  looks like the best channel, because it has been earning for longer.
- **Recency is measured against the last day in the data,** never `CURRENT_DATE`. A model
  that reads the wall clock produces different numbers every day from identical source data.
- **Point-in-time joins.** `fct_orders` carries the plan the user was on *at the moment of
  the order*, from a type 2 dimension, so re-running last quarter's revenue-by-plan report
  today does not silently re-attribute every order of every user who has upgraded since.

### An A/B readout, including the parts that invalidate it

`mart_experiment_readout` computes conversion by variant, absolute and relative lift, a
two-proportion z-test, a 95% interval and a sample-ratio-mismatch check — in SQL. The
normal tail is Abramowitz & Stegun 7.1.26 evaluated with `EXP()` and arithmetic, accurate to
~1.5e-7, which is orders of magnitude tighter than the sampling noise it is applied to.

Four decisions do the real work:

1. **Intention to treat.** Everyone assigned is analysed, including users who never reached
   checkout. Filtering to "users who saw the new screen" conditions on a post-assignment
   behaviour and re-introduces exactly the selection bias randomisation removed.
2. **A fixed 14-day window per user**, not a calendar cutoff — otherwise early-assigned
   users get more time to convert than late ones, and that bias is not symmetric between arms.
3. **Censoring.** Users whose window has not closed are excluded, not counted as failures.
4. **SRM before lift.** If the arms are not split in the promised ratio, the randomisation is
   broken and the lift is uninterpretable regardless of its p-value.

The interval uses the **unpooled** standard error (it describes the estimated difference);
the significance test uses the **pooled** one (it assumes the null that both arms share a
rate). Using one for both is a common and quietly wrong shortcut.

### Query performance, measured honestly

Each benchmark is timed with its supporting index and with **every** index on the table under
test removed. Dropping only the benchmark's own index leaves the planner a perfectly good
alternative — several of these tables carry an index declared by their own model — and
reduces the measured effect to noise. That is how most index benchmarks end up meaningless.

From the committed export (median of 5 runs, warm cache, single-threaded, one machine —
these demonstrate access-path selection, not database performance, and absolute times move
noticeably with machine load; the ratios are the stable part):

| Query | With index | No index | Plan changes from | Result |
|---|---|---|---|---|
| One user's event history | 0.27 ms | 91 ms | `SCAN fct_events` + temp B-tree sort → `SEARCH … USING INDEX` | **334×** |
| Rolling 28-day active users | 2.6 s | 12.5 s | `SCAN a LEFT-JOIN` → indexed range seek | **4.8×** |
| Funnel step counts by month | 205 ms | 1,118 ms | `SCAN` → `SEARCH … USING COVERING INDEX` | **5.4×** |
| Point-in-time SCD2 join | 37 ms | 39 ms | `AUTOMATIC COVERING INDEX` either way | **1.06× — no gain** |

The last row is the useful one and is kept deliberately. The plan explains it: with no index
available SQLite *builds a transient one itself*, because the dimension is small enough that
constructing it costs less than scanning it once per order. Indexes still matter — but on a
small dimension one is often already being built for you, and the write cost is better spent
on the large table across the join.

## Project layout

```
sql-prod-analytics/
├── analytics/
│   ├── runner.py         # header parsing, DAG, templating, materialisation, run log
│   ├── quality.py        # test discovery and execution, severity handling
│   ├── profile.py        # index benchmarks with EXPLAIN QUERY PLAN capture
│   ├── seed.py           # synthetic source data, defects included
│   ├── export_web.py     # single JSON payload for the dashboard
│   ├── db.py             # connection, pragmas, order-independent checksums
│   └── config.py
├── sql/
│   ├── staging/          # 6 models: dedup, typing, normalisation, FX
│   ├── marts/core/       # 7 models: date spine, dim_user, SCD2, sessionised events, facts
│   ├── marts/analytics/  # 8 marts: retention, funnel, MRR, RFM, engagement, experiment, channels, features
│   └── tests/            # 31 assertions
├── docs/                 # static dashboard (GitHub Pages)
└── requirements.txt      # empty by design
```

## Commands

```bash
python -m analytics seed                      # regenerate the raw layer
python -m analytics build                     # run the DAG
python -m analytics build --full-refresh      # rebuild incremental models from scratch
python -m analytics build --select mart_funnel  # that model and everything upstream of it
python -m analytics test                      # data-quality suite (non-zero exit on failure)
python -m analytics verify                    # checksum incremental output vs a full rebuild
python -m analytics profile                   # index benchmarks
python -m analytics docs                      # export docs/data/warehouse.json
python -m analytics all                       # all of the above, in order
```

To view the dashboard locally, serve `docs/` over HTTP — `fetch()` is blocked on `file://`:

```bash
python -m http.server 8000 --directory docs
```

## Why SQLite

Because the project has to be reproducible with one command, no server, no container and no
credentials. Everything that matters here — the DAG, the incremental strategy, the test
convention, the window-function SQL, the point-in-time join — transfers to
Postgres/BigQuery/Snowflake unchanged in shape. What would change is the physical layer:
partitioning and clustering instead of B-tree indexes, and a warehouse that parallelises the
DAG instead of running it single-threaded.

## Known simplifications

Stated rather than hidden, because each one would matter in a real deployment:

- **FX rates are static.** A 2024 order is converted at today's rate, which is wrong for
  period-over-period revenue in a currency that moved. A real build joins a daily rate feed;
  the join *shape* is what is being demonstrated.
- **The source data is synthetic**, generated from a fixed seed. The defects in it are real
  in kind, but their rates are chosen, not observed.
- **90-day realised revenue is a payback measure, not a projected lifetime value.** It is
  named `revenue_90d`, not `LTV`, for that reason.
- **Timings are single-machine and warm-cache.** They demonstrate access-path selection.
- **The runner has no scheduler, no state backend and no parallelism.** It is the smallest
  thing that correctly orders and materialises a DAG, not a replacement for one.

## Resume bullet points

- Built a SQL-first product-analytics warehouse (21 models, staging → dimensional core →
  8 analytics marts) with a custom Python orchestrator that parses per-model header
  contracts, topologically sorts the dependency DAG, detects cycles, and reports the
  critical path; full rebuild of 612k events in 27.5s with zero third-party dependencies.
- Implemented incremental loading with a delete+insert strategy and a 3-day lookback window
  for late-arriving events, and proved idempotency by comparing order-independent content
  hashes of the incremental result against a full rebuild — identical row count and digest.
- Wrote a 31-assertion data-quality suite in the dbt convention (a test returns the rows that
  should not exist) with error/warn severity, covering grain uniqueness, referential
  integrity, SCD Type 2 interval overlap, join fan-out reconciled on both row count and
  summed revenue, and time-series nesting invariants; wired to fail the build on error.
- Modelled Slowly Changing Dimensions (Type 2) with validity intervals and point-in-time
  joins so historical revenue reports stay reproducible when users change plan, and
  sessionised a 612k-row event stream with a gaps-and-islands window pattern (LAG → gap flag
  → running SUM) on a 30-minute inactivity threshold.
- Built analytics marts for cohort retention with explicit censoring, a session-scoped
  conversion funnel, a reconciling MRR waterfall (new/expansion/contraction/churn/
  reactivation, opening + movement = closing enforced by test), RFM segmentation via
  NTILE(5), rolling DAU/WAU/MAU, and CAC vs 90-day payback by channel.
- Implemented a two-proportion A/B test readout entirely in SQL — intention-to-treat with a
  fixed per-user exposure window, pooled SE for the test and unpooled SE for the interval,
  a sample-ratio-mismatch chi-square gate, and the normal tail via an Abramowitz & Stegun
  polynomial — detecting a +17.3% relative lift (p = 0.0002, 95% CI [2.7, 8.5]pp).
- Benchmarked four production queries with and without supporting indexes, suppressing all
  competing indexes on the tables under test for a fair comparison, and captured
  `EXPLAIN QUERY PLAN` in both states: up to 334x on selective lookups and ~5x on a rolling
  range join, with one honest null result explained by SQLite's automatic transient index.
- Shipped a dependency-free static dashboard (hand-rolled SVG, no chart library) rendering
  the lineage graph, build timings, test results, and every mart, from a single JSON payload
  exported by the pipeline.

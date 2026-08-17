"""Generates the raw layer: what a warehouse actually receives from upstream.

The point of this module is *not* to produce clean data. It simulates a
product's event stream and billing system the way they really land in a
warehouse -- at-least-once delivery (duplicate events), restated dimension rows,
inconsistent string casing, mixed currencies, NULLs where the SDK dropped a
field, and a small number of rows with timestamps that precede the user's own
signup because a phone's clock was wrong.

Every defect below is deliberate, deterministic under `RANDOM_SEED`, and is
either cleaned in the staging layer or caught by a test in `sql/tests/`.
"""

from __future__ import annotations

import math
import random
import sqlite3
from datetime import datetime, timedelta

from .config import RANDOM_SEED, SIM_END, SIM_START

# --------------------------------------------------------------------------
# Product definition
# --------------------------------------------------------------------------

N_USERS = 9000

# Acquisition channels. `quality` is the mean of the latent per-user engagement
# score drawn for users from that channel -- it drives retention half-life and
# purchase propensity, which is what makes the CAC/LTV mart non-trivial.
CHANNELS = {
    "organic_search": {"share": 0.24, "quality": 0.62, "cac_usd": 0.0, "cpc": 0.0},
    "paid_search": {"share": 0.18, "quality": 0.49, "cac_usd": 14.5, "cpc": 1.35},
    "paid_social": {"share": 0.22, "quality": 0.35, "cac_usd": 9.2, "cpc": 0.72},
    "referral": {"share": 0.11, "quality": 0.71, "cac_usd": 0.0, "cpc": 0.0},
    "email": {"share": 0.10, "quality": 0.58, "cac_usd": 0.0, "cpc": 0.0},
    "direct": {"share": 0.15, "quality": 0.66, "cac_usd": 0.0, "cpc": 0.0},
}

COUNTRIES = [
    ("US", 0.34), ("IN", 0.17), ("GB", 0.09), ("DE", 0.08), ("BR", 0.07),
    ("CA", 0.06), ("FR", 0.05), ("AU", 0.04), ("JP", 0.04), ("NG", 0.03),
    ("MX", 0.03),
]

PLATFORMS = [("ios", 0.42), ("android", 0.40), ("web", 0.18)]

APP_VERSIONS = ["3.8.0", "3.9.1", "4.0.0", "4.1.2", "4.2.0"]

# Feature-flagged surfaces, with the date each shipped. Adoption ramps after
# launch, which is what `mart_feature_adoption` is meant to show.
FEATURES = {
    "feature_playlists": {"launched": "2024-01-01", "ceiling": 0.46},
    "feature_offline_mode": {"launched": "2024-05-15", "ceiling": 0.31},
    "feature_ai_search": {"launched": "2024-11-01", "ceiling": 0.38},
    "feature_social_share": {"launched": "2025-02-10", "ceiling": 0.19},
}

PLANS = {
    "basic": 899,
    "plus": 1499,
    "pro": 2499,
}

EXPERIMENT = {
    "name": "checkout_redesign_v2",
    "start": "2025-01-15",
    "end": "2025-06-15",
    # Relative lift applied to the checkout -> purchase step for treatment.
    "treatment_lift": 1.16,
}

CURRENCIES = [("USD", 0.72), ("EUR", 0.17), ("GBP", 0.11)]


# --------------------------------------------------------------------------
# Small helpers
# --------------------------------------------------------------------------

def _pick(rng: random.Random, weighted: list[tuple[str, float]]) -> str:
    r = rng.random()
    acc = 0.0
    for name, w in weighted:
        acc += w
        if r <= acc:
            return name
    return weighted[-1][0]


def _clamp(x: float, lo: float, hi: float) -> float:
    return max(lo, min(hi, x))


def _ts(dt: datetime) -> str:
    return dt.strftime("%Y-%m-%d %H:%M:%S")


def _messy_channel(rng: random.Random, channel: str) -> str:
    """Upstream never normalises strings. Neither do we, until staging."""
    roll = rng.random()
    if roll < 0.06:
        return channel.upper()
    if roll < 0.12:
        return f"  {channel} "
    if roll < 0.16:
        return channel.replace("_", "-")
    return channel


# --------------------------------------------------------------------------
# Schema
# --------------------------------------------------------------------------

RAW_SCHEMA = """
DROP TABLE IF EXISTS raw_users;
CREATE TABLE raw_users (
    user_id        TEXT,
    signup_ts      TEXT,
    country        TEXT,
    channel        TEXT,
    device         TEXT,
    referrer_domain TEXT,
    _loaded_at     TEXT
);

DROP TABLE IF EXISTS raw_events;
CREATE TABLE raw_events (
    event_id    TEXT,
    user_id     TEXT,
    event_ts    TEXT,
    event_name  TEXT,
    platform    TEXT,
    app_version TEXT,
    _loaded_at  TEXT
);

DROP TABLE IF EXISTS raw_orders;
CREATE TABLE raw_orders (
    order_id       TEXT,
    user_id        TEXT,
    order_ts       TEXT,
    currency       TEXT,
    gross_amount   REAL,
    discount_amount REAL,
    refund_amount  REAL,
    status         TEXT,
    _loaded_at     TEXT
);

DROP TABLE IF EXISTS raw_subscriptions;
CREATE TABLE raw_subscriptions (
    subscription_id TEXT,
    user_id         TEXT,
    plan            TEXT,
    mrr_cents       INTEGER,
    started_ts      TEXT,
    ended_ts        TEXT,
    end_reason      TEXT,
    _loaded_at      TEXT
);

DROP TABLE IF EXISTS raw_marketing_spend;
CREATE TABLE raw_marketing_spend (
    spend_date  TEXT,
    channel     TEXT,
    spend_usd   REAL,
    impressions INTEGER,
    clicks      INTEGER,
    _loaded_at  TEXT
);

DROP TABLE IF EXISTS raw_experiment_assignments;
CREATE TABLE raw_experiment_assignments (
    experiment  TEXT,
    user_id     TEXT,
    variant     TEXT,
    assigned_ts TEXT,
    _loaded_at  TEXT
);
"""


# --------------------------------------------------------------------------
# Generation
# --------------------------------------------------------------------------

def generate(conn: sqlite3.Connection, seed: int = RANDOM_SEED, verbose: bool = True) -> dict:
    rng = random.Random(seed)
    conn.executescript(RAW_SCHEMA)

    sim_start = datetime.strptime(SIM_START, "%Y-%m-%d")
    sim_end = datetime.strptime(SIM_END, "%Y-%m-%d")
    total_days = (sim_end - sim_start).days

    users = _generate_users(rng, sim_start, total_days)
    events, orders, subscriptions, assignments = _simulate(rng, users, sim_start, sim_end)
    spend = _generate_spend(rng, users)

    stats = {
        "raw_users": _insert_users(conn, rng, users),
        "raw_events": _insert_events(conn, rng, events),
        "raw_orders": _insert(conn, "raw_orders", 9, orders),
        "raw_subscriptions": _insert(conn, "raw_subscriptions", 8, subscriptions),
        "raw_marketing_spend": _insert(conn, "raw_marketing_spend", 6, spend),
        "raw_experiment_assignments": _insert(conn, "raw_experiment_assignments", 5, assignments),
    }
    conn.commit()

    if verbose:
        for table, n in stats.items():
            print(f"  {table:<30} {n:>9,} rows")
    return stats


def _generate_users(rng: random.Random, sim_start: datetime, total_days: int) -> list[dict]:
    """Signups follow a growth trend plus two paid-acquisition pushes."""
    channel_names = list(CHANNELS)
    channel_weights = [CHANNELS[c]["share"] for c in channel_names]

    # Build a daily signup intensity curve, then sample users from it.
    intensity = []
    for d in range(total_days + 1):
        day = sim_start + timedelta(days=d)
        trend = 1.0 + 1.15 * (d / max(total_days, 1))
        weekly = 1.0 + 0.18 * math.sin(2 * math.pi * (d % 7) / 7.0)
        push = 1.0
        if day.strftime("%Y-%m") in ("2024-09", "2025-03"):
            push = 1.55
        intensity.append(trend * weekly * push)
    scale = N_USERS / sum(intensity)

    users: list[dict] = []
    uid = 0
    for d, w in enumerate(intensity):
        n = int(w * scale) + (1 if rng.random() < ((w * scale) % 1) else 0)
        day = sim_start + timedelta(days=d)
        for _ in range(n):
            uid += 1
            channel = rng.choices(channel_names, weights=channel_weights, k=1)[0]
            q = _clamp(rng.gauss(CHANNELS[channel]["quality"], 0.17), 0.02, 0.98)
            signup = day + timedelta(
                hours=rng.randint(0, 23), minutes=rng.randint(0, 59), seconds=rng.randint(0, 59)
            )
            users.append({
                "user_id": f"u_{uid:06d}",
                "signup": signup,
                "country": _pick(rng, COUNTRIES),
                "channel": channel,
                "device": _pick(rng, PLATFORMS),
                "quality": q,
                # Retention half-life in days: engaged users decay far slower.
                "halflife": 3.0 + 46.0 * (q ** 1.6),
            })
    return users


def _simulate(rng, users, sim_start, sim_end):
    """Walk each user forward day by day, emitting sessions, orders and billing."""
    events: list[tuple] = []
    orders: list[tuple] = []
    subscriptions: list[tuple] = []
    assignments: list[tuple] = []

    exp_start = datetime.strptime(EXPERIMENT["start"], "%Y-%m-%d")
    exp_end = datetime.strptime(EXPERIMENT["end"], "%Y-%m-%d")
    feature_launch = {f: datetime.strptime(v["launched"], "%Y-%m-%d") for f, v in FEATURES.items()}

    ev_no = 0
    order_no = 0
    sub_no = 0

    for u in users:
        q = u["quality"]
        signup = u["signup"]
        horizon = min((sim_end - signup).days, 420)
        if horizon < 0:
            continue

        base_active = 0.16 + 0.46 * q
        variant = None
        idle_streak = 0
        active_days = 0

        for d in range(horizon + 1):
            day = signup + timedelta(days=d)
            p_active = base_active * math.exp(-d / u["halflife"])
            # Weekend lift: this is a consumer product.
            if day.weekday() >= 5:
                p_active *= 1.22
            if p_active < 0.004 or idle_streak > 45 or active_days > 130:
                break
            if rng.random() > p_active:
                idle_streak += 1
                continue
            idle_streak = 0
            active_days += 1

            # Experiment assignment happens on the first session inside the window.
            if variant is None and exp_start <= day <= exp_end:
                variant = "treatment" if rng.random() < 0.5 else "control"
                assignments.append((
                    EXPERIMENT["name"], u["user_id"], variant,
                    _ts(day + timedelta(minutes=rng.randint(0, 600))), _ts(day + timedelta(days=1)),
                ))

            n_sessions = 1 + (1 if rng.random() < 0.26 else 0) + (1 if rng.random() < 0.08 else 0)
            for _ in range(n_sessions):
                start = day.replace(hour=0, minute=0, second=0) + timedelta(
                    minutes=rng.randint(6 * 60, 23 * 60), seconds=rng.randint(0, 59)
                )
                cursor = start
                platform = u["device"] if rng.random() < 0.88 else _pick(rng, PLATFORMS)
                version = APP_VERSIONS[min(int((day - sim_start).days / 130), len(APP_VERSIONS) - 1)]

                def emit(name: str, at: datetime):
                    nonlocal ev_no
                    ev_no += 1
                    events.append((
                        f"e_{ev_no:08d}", u["user_id"], _ts(at), name,
                        platform, version,
                    ))

                emit("app_open", cursor)
                cursor += timedelta(seconds=rng.randint(4, 40))

                for _ in range(rng.randint(1, 5)):
                    emit("view_catalog" if rng.random() < 0.35 else "view_item", cursor)
                    cursor += timedelta(seconds=rng.randint(8, 150))

                for feat, spec in FEATURES.items():
                    if day < feature_launch[feat]:
                        continue
                    weeks_live = (day - feature_launch[feat]).days / 7.0
                    ramp = 1 - math.exp(-weeks_live / 9.0)
                    if rng.random() < spec["ceiling"] * ramp * (0.35 + 0.9 * q) * 0.5:
                        emit(feat, cursor)
                        cursor += timedelta(seconds=rng.randint(10, 120))

                # Purchase funnel.
                p_cart = 0.10 + 0.34 * q
                if rng.random() < p_cart:
                    emit("add_to_cart", cursor)
                    cursor += timedelta(seconds=rng.randint(15, 200))
                    if rng.random() < 0.52 + 0.24 * q:
                        emit("start_checkout", cursor)
                        cursor += timedelta(seconds=rng.randint(20, 240))
                        p_purchase = 0.20 + 0.30 * q
                        if variant == "treatment" and exp_start <= day <= exp_end:
                            p_purchase *= EXPERIMENT["treatment_lift"]
                        if rng.random() < min(p_purchase, 0.95):
                            emit("purchase", cursor)
                            order_no += 1
                            orders.append(_make_order(rng, order_no, u, cursor))
                            cursor += timedelta(seconds=rng.randint(5, 60))

        # ---- Billing lifecycle -------------------------------------------
        if rng.random() < 0.14 + 0.42 * q:
            sub_no = _make_subscription_life(rng, u, sim_end, subscriptions, events, sub_no)

    return events, orders, subscriptions, assignments


def _make_order(rng, order_no, user, at) -> tuple:
    currency = _pick(rng, CURRENCIES)
    gross = round(rng.choice([6.99, 9.99, 12.99, 14.99, 19.99, 24.99, 34.99, 49.99]) *
                  (1 + 0.25 * rng.random()), 2)
    discount = round(gross * rng.choice([0.0, 0.0, 0.0, 0.1, 0.15, 0.25]), 2)
    refunded = round(gross - discount, 2) if rng.random() < 0.035 else 0.0
    status = "refunded" if refunded > 0 else ("completed" if rng.random() > 0.02 else "failed")
    return (
        f"o_{order_no:07d}", user["user_id"], _ts(at), currency,
        gross, discount, refunded, status, _ts(at + timedelta(hours=rng.randint(1, 30))),
    )


def _make_subscription_life(rng, user, sim_end, subscriptions, events, sub_no) -> int:
    """Trial -> paid -> (upgrade / downgrade)* -> churn -> (reactivate)?"""
    q = user["quality"]
    trial_start = user["signup"] + timedelta(days=rng.randint(0, 21), hours=rng.randint(0, 23))
    if trial_start > sim_end:
        return sub_no

    events.append((None, user["user_id"], _ts(trial_start), "start_trial",
                   user["device"], APP_VERSIONS[-1]))

    if rng.random() > 0.42 + 0.34 * q:            # trial expired without converting
        return sub_no

    plan = _pick(rng, [("basic", 0.46), ("plus", 0.37), ("pro", 0.17)])
    start = trial_start + timedelta(days=14)
    if start > sim_end:
        return sub_no
    events.append((None, user["user_id"], _ts(start), "subscribe",
                   user["device"], APP_VERSIONS[-1]))

    while start <= sim_end:
        # Monthly churn hazard falls with tenure and with engagement quality.
        tenure_months = 0
        cursor = start
        while True:
            tenure_months += 1
            hazard = (0.13 - 0.055 * q) / (1 + 0.16 * tenure_months)
            p_change = 0.045 + 0.05 * q
            roll = rng.random()
            nxt = cursor + timedelta(days=30)
            if nxt > sim_end:
                sub_no += 1
                subscriptions.append((
                    f"s_{sub_no:06d}", user["user_id"], plan, PLANS[plan],
                    _ts(start), None, None, _ts(sim_end),
                ))
                return sub_no
            if roll < hazard:
                sub_no += 1
                subscriptions.append((
                    f"s_{sub_no:06d}", user["user_id"], plan, PLANS[plan],
                    _ts(start), _ts(nxt), "churn", _ts(nxt + timedelta(hours=4)),
                ))
                events.append((None, user["user_id"], _ts(nxt), "cancel_subscription",
                               user["device"], APP_VERSIONS[-1]))
                # Win-back: a minority come back after a gap.
                if rng.random() < 0.10 + 0.14 * q:
                    gap = timedelta(days=rng.randint(35, 150))
                    if nxt + gap > sim_end:
                        return sub_no
                    start = nxt + gap
                    plan = _pick(rng, [("basic", 0.5), ("plus", 0.34), ("pro", 0.16)])
                    events.append((None, user["user_id"], _ts(start), "subscribe",
                                   user["device"], APP_VERSIONS[-1]))
                    break
                return sub_no
            if roll < hazard + p_change:
                order = ["basic", "plus", "pro"]
                i = order.index(plan)
                # Upgrades outnumber downgrades roughly 2:1 in a healthy product.
                new_i = min(i + 1, 2) if rng.random() < 0.66 else max(i - 1, 0)
                if new_i != i:
                    sub_no += 1
                    reason = "upgrade" if new_i > i else "downgrade"
                    subscriptions.append((
                        f"s_{sub_no:06d}", user["user_id"], plan, PLANS[plan],
                        _ts(start), _ts(nxt), reason, _ts(nxt + timedelta(hours=2)),
                    ))
                    plan = order[new_i]
                    start = nxt
                    cursor = nxt
                    continue
            cursor = nxt


def _generate_spend(rng, users) -> list[tuple]:
    """Spend is derived from realised signups so that CAC lands in a sane range."""
    by_day: dict[tuple[str, str], int] = {}
    for u in users:
        if CHANNELS[u["channel"]]["cac_usd"] == 0:
            continue
        key = (u["signup"].strftime("%Y-%m-%d"), u["channel"])
        by_day[key] = by_day.get(key, 0) + 1

    rows = []
    for (day, channel), n in sorted(by_day.items()):
        cac = CHANNELS[channel]["cac_usd"] * rng.uniform(0.78, 1.28)
        spend = round(n * cac, 2)
        cpc = CHANNELS[channel]["cpc"] * rng.uniform(0.85, 1.2)
        clicks = max(int(spend / cpc), n)
        impressions = int(clicks / rng.uniform(0.012, 0.035))
        rows.append((day, _messy_channel(rng, channel), spend, impressions, clicks,
                     f"{day} 23:50:00"))
    return rows


# --------------------------------------------------------------------------
# Loading, with the defects a real landing zone contains
# --------------------------------------------------------------------------

def _insert(conn: sqlite3.Connection, table: str, ncols: int, rows: list[tuple]) -> int:
    placeholders = ",".join("?" * ncols)
    conn.executemany(f"INSERT INTO {table} VALUES ({placeholders})", rows)
    return len(rows)


def _insert_users(conn, rng, users) -> int:
    rows = []
    for u in users:
        loaded = _ts(u["signup"] + timedelta(minutes=rng.randint(2, 90)))
        country = u["country"] if rng.random() > 0.015 else None   # SDK dropped the field
        rows.append((
            u["user_id"], _ts(u["signup"]), country, _messy_channel(rng, u["channel"]),
            u["device"], f"{u['channel']}.example.com" if u["channel"] == "referral" else None,
            loaded,
        ))
        # ~0.8% of users are restated later by upstream with a corrected country.
        if rng.random() < 0.008:
            rows.append((
                u["user_id"], _ts(u["signup"]), _pick(rng, COUNTRIES),
                _messy_channel(rng, u["channel"]), u["device"], None,
                _ts(u["signup"] + timedelta(days=rng.randint(1, 30))),
            ))
    rng.shuffle(rows)
    return _insert(conn, "raw_users", 7, rows)


def _insert_events(conn, rng, events) -> int:
    rows = []
    n = 0
    for row in events:
        n += 1
        event_id = row[0] or f"e_x{n:08d}"
        ts, name, platform, version = row[2], row[3], row[4], row[5]
        # The SDK loses `platform` on a small share of web sessions.
        if rng.random() < 0.011:
            platform = None
        # Clock skew: a few devices report a timestamp before the user existed.
        if rng.random() < 0.0009:
            ts = _ts(datetime.strptime(ts, "%Y-%m-%d %H:%M:%S") - timedelta(days=rng.randint(30, 400)))
        loaded = _ts(datetime.strptime(ts, "%Y-%m-%d %H:%M:%S") + timedelta(minutes=rng.randint(1, 25)))
        rows.append((event_id, row[1], ts, name, platform, version, loaded))
        # At-least-once delivery: the same event_id lands twice, later.
        if rng.random() < 0.015:
            rows.append((event_id, row[1], ts, name, platform, version,
                         _ts(datetime.strptime(loaded, "%Y-%m-%d %H:%M:%S") + timedelta(hours=2))))

    batch = 25000
    total = 0
    for i in range(0, len(rows), batch):
        total += _insert(conn, "raw_events", 7, rows[i:i + batch])
    return total

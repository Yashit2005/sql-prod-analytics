-- model: fct_subscription_months
-- materialized: table
-- depends_on: stg_subscriptions, dim_date
-- index: month_start
-- index: user_id, month_index
-- tags: core, fact
-- description: Subscription snapshot at each month boundary: exactly one row per subscribed user per month, carrying the MRR recognised for that month.

-- "Active in month M" is defined as *active at the month boundary*: the term
-- had started, and had not ended, at 00:00 on the first of the following month.
-- Any other definition (active at any point during the month, active on the
-- 1st, pro-rated by days) produces a different MRR series, so the definition is
-- pinned here rather than being re-invented per query.
WITH months AS (
    SELECT DISTINCT month_start, month_index
    FROM dim_date
),

snapshots AS (
    SELECT
        m.month_start,
        m.month_index,
        s.user_id,
        s.subscription_id,
        s.plan,
        s.mrr_cents,
        s.started_at,
        ROW_NUMBER() OVER (
            PARTITION BY s.user_id, m.month_start
            ORDER BY s.started_at DESC, s.subscription_id DESC
        ) AS term_rank
    FROM months m
    JOIN stg_subscriptions s
      ON s.started_at < DATETIME(m.month_start, '+1 month')
     AND (s.ended_at IS NULL OR s.ended_at >= DATETIME(m.month_start, '+1 month'))
)

SELECT
    month_start,
    month_index,
    user_id,
    subscription_id,
    plan,
    mrr_cents,
    -- Tenure in whole months on the current term. Drives the retention-by-
    -- tenure cut and makes "churn is front-loaded" checkable rather than folklore.
    CAST(month_index
         - (CAST(STRFTIME('%Y', started_at) AS INTEGER) * 12
            + CAST(STRFTIME('%m', started_at) AS INTEGER)) AS INTEGER) AS tenure_months
FROM snapshots
-- Overlapping terms should not exist, but if a billing system emits one the
-- newest term wins and the duplicate is caught by unique__fct_subscription_months.
WHERE term_rank = 1

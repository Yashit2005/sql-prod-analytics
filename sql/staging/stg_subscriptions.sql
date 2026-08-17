-- model: stg_subscriptions
-- materialized: table
-- depends_on: raw_subscriptions
-- index: user_id, started_at
-- tags: staging, fact
-- description: One row per subscription term. A plan change closes one term and opens another, so a user has many rows over their life.

SELECT
    subscription_id,
    user_id,
    LOWER(TRIM(plan))                                   AS plan,
    mrr_cents,
    DATETIME(started_ts)                                AS started_at,
    DATETIME(ended_ts)                                  AS ended_at,
    DATE(started_ts)                                    AS started_date,
    STRFTIME('%Y-%m-01', started_ts)                    AS started_month,
    STRFTIME('%Y-%m-01', ended_ts)                      AS ended_month,
    COALESCE(LOWER(TRIM(end_reason)), 'active')         AS end_reason,
    CASE WHEN ended_ts IS NULL THEN 1 ELSE 0 END        AS is_open,
    -- Term length in whole days; open terms are left NULL rather than being
    -- measured to "now", which would make the number drift on every rebuild.
    CASE
        WHEN ended_ts IS NULL THEN NULL
        ELSE CAST(JULIANDAY(DATE(ended_ts)) - JULIANDAY(DATE(started_ts)) AS INTEGER)
    END                                                 AS term_days
FROM raw_subscriptions
WHERE subscription_id IS NOT NULL
  AND user_id IS NOT NULL
  AND (ended_ts IS NULL OR ended_ts >= started_ts)

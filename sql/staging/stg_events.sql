-- model: stg_events
-- materialized: incremental
-- depends_on: raw_events, stg_users
-- partition_column: event_ts
-- lookback_days: 3
-- index: user_id, event_ts
-- index: event_name, event_date
-- index: event_date
-- tags: staging, fact
-- description: Deduplicated, typed event stream. Drops at-least-once redelivery and rows whose device clock predates the user's own signup.

WITH src AS (
    SELECT
        event_id,
        user_id,
        DATETIME(event_ts)                                          AS event_ts,
        LOWER(TRIM(event_name))                                     AS event_name,
        COALESCE(NULLIF(LOWER(TRIM(platform)), ''), 'unknown')      AS platform,
        app_version,
        _loaded_at,
        rowid AS source_row
    FROM raw_events
    WHERE event_id IS NOT NULL
      AND user_id  IS NOT NULL
      AND event_ts IS NOT NULL
      -- On an incremental run only the trailing window is re-read. The runner
      -- has already deleted that same window from the target table, so this is
      -- a delete+insert, not an append -- which is what makes a re-run a no-op
      -- instead of a duplication.
      {% if is_incremental %}
      AND DATETIME(event_ts) >= {{ incremental_cutoff }}
      {% endif %}
),

-- The transport guarantees at-least-once delivery, so the same event_id can
-- land more than once with a later `_loaded_at`. The FIRST copy is the truth
-- here (a redelivery carries no new information), which is the opposite rule
-- from `stg_users` above, and the reason both rules are written down.
deduplicated AS (
    SELECT
        src.*,
        ROW_NUMBER() OVER (PARTITION BY event_id ORDER BY _loaded_at ASC, source_row ASC) AS delivery_rank
    FROM src
)

SELECT
    d.event_id,
    d.user_id,
    d.event_ts,
    DATE(d.event_ts)                                                    AS event_date,
    STRFTIME('%Y-%m-01', d.event_ts)                                    AS event_month,
    d.event_name,
    d.platform,
    d.app_version,
    CAST(JULIANDAY(DATE(d.event_ts)) - JULIANDAY(u.signup_date) AS INTEGER) AS days_since_signup
FROM deduplicated d
JOIN stg_users u ON u.user_id = d.user_id
WHERE d.delivery_rank = 1
  -- Device clocks drift. Compared at DAY grain, not timestamp grain: a genuine
  -- first-session event often carries a wall-clock time a few hours before the
  -- signup row was written, and dropping those would gut day-0 retention.
  AND DATE(d.event_ts) >= u.signup_date

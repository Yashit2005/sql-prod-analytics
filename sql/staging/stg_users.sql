-- model: stg_users
-- materialized: table
-- depends_on: raw_users
-- index: user_id
-- index: acquisition_channel
-- tags: staging, dimension
-- description: One row per user. Collapses upstream restatements to the latest landed version and normalises the free-text acquisition channel.

-- Upstream re-lands a user row whenever any attribute is corrected, so
-- `raw_users` is not unique on user_id. Keeping the newest `_loaded_at` is the
-- only defensible rule here: the later row is the correction. `rowid` breaks
-- ties so that two rows landed in the same second still resolve deterministically
-- rather than depending on scan order.
WITH ranked AS (
    SELECT
        user_id,
        DATETIME(signup_ts)                                     AS signup_at,
        NULLIF(UPPER(TRIM(country)), '')                        AS country,
        LOWER(REPLACE(TRIM(channel), '-', '_'))                 AS acquisition_channel,
        LOWER(TRIM(device))                                     AS signup_platform,
        referrer_domain,
        ROW_NUMBER() OVER (
            PARTITION BY user_id
            ORDER BY _loaded_at DESC, rowid DESC
        )                                                       AS version_rank
    FROM raw_users
    WHERE user_id   IS NOT NULL
      AND signup_ts IS NOT NULL
)

SELECT
    user_id,
    signup_at,
    DATE(signup_at)                     AS signup_date,
    STRFTIME('%Y-%m-01', signup_at)     AS signup_month,
    COALESCE(country, 'UNKNOWN')        AS country,
    acquisition_channel,
    CASE
        WHEN acquisition_channel IN ('paid_search', 'paid_social') THEN 'paid'
        WHEN acquisition_channel IN ('referral', 'email')          THEN 'owned'
        ELSE 'organic'
    END                                 AS channel_group,
    signup_platform,
    referrer_domain
FROM ranked
WHERE version_rank = 1

-- model: mart_cohort_retention
-- materialized: table
-- depends_on: fct_events, dim_user
-- index: cohort_month, month_number
-- tags: analytics, retention
-- description: Signup-month cohorts by months-since-signup, with an explicit flag for cells that are still censored by the edge of the data.

-- The trap this model exists to avoid: a cohort retention triangle looks like a
-- rectangle, so month 12 for the newest cohort reads as 0% retention when the
-- truth is that month 12 has not happened yet. `is_observable` marks the cells
-- that are real; everything else must be excluded from any average, not
-- averaged in as a zero.
WITH cohort_sizes AS (
    SELECT
        signup_month                                                        AS cohort_month,
        CAST(STRFTIME('%Y', signup_month) AS INTEGER) * 12
            + CAST(STRFTIME('%m', signup_month) AS INTEGER)                 AS cohort_month_index,
        COUNT(*)                                                            AS cohort_users
    FROM dim_user
    GROUP BY signup_month
),

data_edge AS (
    SELECT
        CAST(STRFTIME('%Y', MAX(event_date)) AS INTEGER) * 12
            + CAST(STRFTIME('%m', MAX(event_date)) AS INTEGER) AS last_month_index
    FROM fct_events
),

-- One row per user per month in which they did anything at all. DISTINCT is
-- doing the work of a COUNT(DISTINCT) over a much wider join later on.
user_month_activity AS (
    SELECT DISTINCT
        u.signup_month                                                      AS cohort_month,
        e.user_id,
        (CAST(STRFTIME('%Y', e.event_date) AS INTEGER) * 12
            + CAST(STRFTIME('%m', e.event_date) AS INTEGER))
        - (CAST(STRFTIME('%Y', u.signup_month) AS INTEGER) * 12
            + CAST(STRFTIME('%m', u.signup_month) AS INTEGER))              AS month_number
    FROM fct_events e
    JOIN dim_user u ON u.user_id = e.user_id
)

SELECT
    c.cohort_month,
    c.cohort_users,
    a.month_number,
    COUNT(DISTINCT a.user_id)                                               AS retained_users,
    ROUND(100.0 * COUNT(DISTINCT a.user_id) / c.cohort_users, 2)            AS retention_pct,
    CASE
        WHEN c.cohort_month_index + a.month_number <= (SELECT last_month_index FROM data_edge)
        THEN 1 ELSE 0
    END                                                                     AS is_observable
FROM user_month_activity a
JOIN cohort_sizes c ON c.cohort_month = a.cohort_month
WHERE a.month_number >= 0
GROUP BY c.cohort_month, c.cohort_users, c.cohort_month_index, a.month_number
ORDER BY c.cohort_month, a.month_number

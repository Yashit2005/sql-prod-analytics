-- model: mart_channel_performance
-- materialized: table
-- depends_on: dim_user, fct_orders, stg_marketing_spend
-- index: cohort_month, acquisition_channel
-- tags: analytics, marketing
-- description: Acquisition cost against 90-day realised revenue, by channel and signup month, restricted to cohorts old enough to have a full 90-day window.

-- Two things make a CAC/LTV table trustworthy or useless:
--
--   1. **Equal windows.** Revenue is summed over each user's first 90 days,
--      not over "everything to date". Otherwise the oldest cohort always looks
--      the most profitable, because it has been earning for longer -- an
--      artefact of the calendar, not of channel quality.
--   2. **Cohort maturity.** A cohort younger than 90 days has not finished its
--      window, so it is excluded rather than shown as a collapse in LTV.
--
-- The revenue here is realised order revenue only: it is a payback measure, not
-- a projected lifetime value, and it is named accordingly.
WITH data_edge AS (
    SELECT MAX(order_date) AS last_order_date FROM fct_orders
),

cohorts AS (
    SELECT
        u.signup_month          AS cohort_month,
        u.acquisition_channel,
        u.channel_group,
        COUNT(*)                AS users_acquired
    FROM dim_user u
    GROUP BY u.signup_month, u.acquisition_channel, u.channel_group
),

revenue_90d AS (
    SELECT
        u.signup_month          AS cohort_month,
        u.acquisition_channel,
        SUM(o.net_usd_cents)    AS revenue_90d_cents,
        COUNT(DISTINCT o.user_id) AS purchasers
    FROM fct_orders o
    JOIN dim_user u ON u.user_id = o.user_id
    WHERE o.days_since_signup BETWEEN 0 AND 89
      AND o.is_refunded = 0
    GROUP BY u.signup_month, u.acquisition_channel
),

spend AS (
    SELECT
        spend_month             AS cohort_month,
        channel                 AS acquisition_channel,
        SUM(spend_usd_cents)    AS spend_cents,
        SUM(clicks)             AS clicks
    FROM stg_marketing_spend
    GROUP BY spend_month, channel
)

SELECT
    c.cohort_month,
    c.acquisition_channel,
    c.channel_group,
    c.users_acquired,
    COALESCE(s.spend_cents, 0)                                              AS spend_cents,
    COALESCE(s.clicks, 0)                                                   AS clicks,
    COALESCE(r.purchasers, 0)                                               AS purchasers_90d,
    COALESCE(r.revenue_90d_cents, 0)                                        AS revenue_90d_cents,
    -- Organic channels have no media cost, so CAC is undefined rather than
    -- zero; a zero would make ROAS infinite and quietly poison any ranking.
    CASE WHEN COALESCE(s.spend_cents, 0) > 0
         THEN CAST(ROUND(1.0 * s.spend_cents / c.users_acquired) AS INTEGER) END AS cac_cents,
    CAST(ROUND(1.0 * COALESCE(r.revenue_90d_cents, 0) / c.users_acquired) AS INTEGER)
                                                                            AS revenue_per_user_90d_cents,
    CASE WHEN COALESCE(s.spend_cents, 0) > 0
         THEN ROUND(1.0 * COALESCE(r.revenue_90d_cents, 0) / s.spend_cents, 3) END AS roas_90d,
    ROUND(100.0 * COALESCE(r.purchasers, 0) / c.users_acquired, 2)          AS purchase_rate_90d_pct,
    CASE
        WHEN COALESCE(s.spend_cents, 0) = 0 THEN 'unpaid'
        WHEN COALESCE(r.revenue_90d_cents, 0) > s.spend_cents THEN 'paid back within 90d'
        ELSE 'not yet paid back'
    END                                                                     AS payback_status,
    CASE WHEN JULIANDAY((SELECT last_order_date FROM data_edge))
              - JULIANDAY(DATE(c.cohort_month, '+1 month')) >= 90
         THEN 1 ELSE 0 END                                                  AS cohort_is_mature
FROM cohorts c
LEFT JOIN revenue_90d r
       ON r.cohort_month = c.cohort_month
      AND r.acquisition_channel = c.acquisition_channel
LEFT JOIN spend s
       ON s.cohort_month = c.cohort_month
      AND s.acquisition_channel = c.acquisition_channel
ORDER BY c.cohort_month, c.acquisition_channel

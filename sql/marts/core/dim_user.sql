-- model: dim_user
-- materialized: table
-- depends_on: stg_users, stg_events, stg_orders, stg_subscriptions
-- index: user_id
-- index: signup_month
-- index: acquisition_channel
-- tags: core, dimension
-- description: One row per user with acquisition attributes and lifetime activity boundaries. Grain is guaranteed by aggregating each fact before joining.

-- Every fact is collapsed to user grain in its OWN CTE before it is joined.
-- Joining three one-to-many facts directly onto stg_users would fan the row
-- count out multiplicatively and inflate every SUM downstream -- the single
-- most common way a "simple" dimension table starts lying.
WITH activity AS (
    SELECT
        user_id,
        MIN(event_date)                                     AS first_active_date,
        MAX(event_date)                                     AS last_active_date,
        COUNT(*)                                            AS lifetime_events,
        COUNT(DISTINCT event_date)                          AS active_days,
        MAX(CASE WHEN event_name = 'purchase' THEN 1 ELSE 0 END) AS has_purchased
    FROM stg_events
    GROUP BY user_id
),

revenue AS (
    SELECT
        user_id,
        COUNT(*)                    AS order_count,
        SUM(net_usd_cents)          AS lifetime_net_usd_cents,
        MIN(order_date)             AS first_order_date,
        MAX(order_date)             AS last_order_date
    FROM stg_orders
    GROUP BY user_id
),

billing AS (
    SELECT
        user_id,
        MIN(started_date)                                   AS first_subscription_date,
        COUNT(*)                                            AS subscription_terms,
        MAX(is_open)                                        AS is_currently_subscribed,
        SUM(CASE WHEN end_reason = 'churn' THEN 1 ELSE 0 END) AS churn_events
    FROM stg_subscriptions
    GROUP BY user_id
)

SELECT
    u.user_id,
    u.signup_at,
    u.signup_date,
    u.signup_month,
    u.country,
    u.acquisition_channel,
    u.channel_group,
    u.signup_platform,
    a.first_active_date,
    a.last_active_date,
    COALESCE(a.lifetime_events, 0)                          AS lifetime_events,
    COALESCE(a.active_days, 0)                              AS active_days,
    COALESCE(a.has_purchased, 0)                            AS has_purchased,
    COALESCE(r.order_count, 0)                              AS order_count,
    COALESCE(r.lifetime_net_usd_cents, 0)                   AS lifetime_net_usd_cents,
    r.first_order_date,
    r.last_order_date,
    b.first_subscription_date,
    COALESCE(b.subscription_terms, 0)                       AS subscription_terms,
    COALESCE(b.is_currently_subscribed, 0)                  AS is_currently_subscribed,
    COALESCE(b.churn_events, 0)                             AS churn_events,
    CASE WHEN b.first_subscription_date IS NOT NULL THEN 1 ELSE 0 END AS ever_subscribed,
    -- Tenure is measured to the last day of loaded data, not to the wall clock,
    -- so a rebuild of an old snapshot reproduces the same number.
    CAST(JULIANDAY((SELECT MAX(event_date) FROM stg_events))
         - JULIANDAY(u.signup_date) AS INTEGER)             AS tenure_days,
    CASE
        WHEN a.user_id IS NULL                              THEN 'never_activated'
        WHEN b.is_currently_subscribed = 1                  THEN 'subscriber'
        WHEN COALESCE(r.order_count, 0) > 0                 THEN 'purchaser'
        ELSE 'free_active'
    END                                                     AS lifecycle_stage
FROM stg_users u
LEFT JOIN activity a ON a.user_id = u.user_id
LEFT JOIN revenue  r ON r.user_id = u.user_id
LEFT JOIN billing  b ON b.user_id = u.user_id

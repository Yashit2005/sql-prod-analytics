-- model: fct_orders
-- materialized: table
-- depends_on: stg_orders, dim_user, dim_user_plan_scd2
-- index: order_date
-- index: user_id
-- index: acquisition_channel, order_month
-- tags: core, fact
-- description: Order fact enriched with acquisition attributes and the plan the user was actually on at the moment of the order.

SELECT
    o.order_id,
    o.user_id,
    o.order_ts,
    o.order_date,
    o.order_month,
    o.currency,
    o.status,
    o.gross_usd_cents,
    o.discount_usd_cents,
    o.refund_usd_cents,
    o.net_usd_cents,
    o.is_refunded,
    u.acquisition_channel,
    u.channel_group,
    u.country,
    u.signup_month                                                  AS cohort_month,
    CAST(JULIANDAY(o.order_date) - JULIANDAY(u.signup_date) AS INTEGER) AS days_since_signup,
    -- Point-in-time join against the type 2 dimension. `plan` here is the plan
    -- the user held when the order was placed, which is what revenue-by-plan
    -- needs; joining dim_user instead would attribute every historical order to
    -- whatever plan the user happens to be on today.
    COALESCE(p.plan, 'none')                                        AS plan_at_order,
    ROW_NUMBER() OVER (PARTITION BY o.user_id ORDER BY o.order_ts)   AS order_sequence,
    CASE WHEN ROW_NUMBER() OVER (PARTITION BY o.user_id ORDER BY o.order_ts) = 1
         THEN 1 ELSE 0 END                                          AS is_first_order
FROM stg_orders o
JOIN dim_user u
  ON u.user_id = o.user_id
LEFT JOIN dim_user_plan_scd2 p
  ON p.user_id    = o.user_id
 AND o.order_ts  >= p.valid_from
 AND o.order_ts   < p.valid_to

-- test: assert_fct_orders_does_not_fan_out
-- model: fct_orders
-- severity: error
-- description: fct_orders joins a type 2 dimension on a timestamp range. If two validity intervals ever overlap, an order matches twice and revenue doubles for the affected users. Both row count AND summed revenue are reconciled against stg_orders, because a fan-out plus an offsetting filter can preserve one while breaking the other.

SELECT
    (SELECT COUNT(*)             FROM stg_orders) AS stg_rows,
    (SELECT COUNT(*)             FROM fct_orders) AS fct_rows,
    (SELECT SUM(net_usd_cents)   FROM stg_orders) AS stg_net_cents,
    (SELECT SUM(net_usd_cents)   FROM fct_orders) AS fct_net_cents
WHERE (SELECT COUNT(*)           FROM stg_orders) <> (SELECT COUNT(*)           FROM fct_orders)
   OR (SELECT SUM(net_usd_cents) FROM stg_orders) <> (SELECT SUM(net_usd_cents) FROM fct_orders)

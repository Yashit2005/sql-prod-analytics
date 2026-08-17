-- test: not_null__stg_orders__money
-- model: stg_orders
-- severity: error
-- description: Money columns must be non-NULL integers. A NULL cent value poisons SUM() silently in some engines and loudly in others; neither is acceptable in a revenue table.

SELECT order_id, gross_usd_cents, net_usd_cents
FROM stg_orders
WHERE gross_usd_cents IS NULL
   OR net_usd_cents   IS NULL
   OR TYPEOF(net_usd_cents) <> 'integer'

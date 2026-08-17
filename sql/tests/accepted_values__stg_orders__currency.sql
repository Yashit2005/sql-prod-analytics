-- test: accepted_values__stg_orders__currency
-- model: stg_orders
-- severity: error
-- description: Every order currency must have an FX rate. A currency with no rate is filtered out by the staging model, so this test is what stops that filter from silently deleting revenue when billing adds a new market.

SELECT
    r.currency,
    COUNT(*) AS orders_dropped
FROM raw_orders r
WHERE UPPER(TRIM(r.currency)) NOT IN ('USD', 'EUR', 'GBP')
GROUP BY r.currency

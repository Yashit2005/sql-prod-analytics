-- model: stg_orders
-- materialized: table
-- depends_on: raw_orders
-- index: user_id, order_ts
-- index: order_date
-- tags: staging, fact
-- description: Order lines converted to USD cents. Money is integer cents everywhere downstream; refunds are netted rather than deleted.

-- Two decisions worth defending:
--
--   1. Money is stored as INTEGER cents, never as a float. Floating-point
--      dollars accumulate representation error the moment you SUM() a few
--      hundred thousand of them, and revenue that does not tie out to the
--      billing system is worse than no revenue number at all.
--   2. A refunded order stays in the table with `net_amount_usd_cents`
--      reduced. Deleting it would make historical daily revenue silently
--      change every time an old order is refunded.
WITH ranked AS (
    SELECT
        order_id,
        user_id,
        DATETIME(order_ts)                          AS order_ts,
        UPPER(TRIM(currency))                       AS currency,
        gross_amount,
        COALESCE(discount_amount, 0)                AS discount_amount,
        COALESCE(refund_amount, 0)                  AS refund_amount,
        LOWER(TRIM(status))                         AS status,
        ROW_NUMBER() OVER (PARTITION BY order_id ORDER BY _loaded_at DESC, rowid DESC) AS version_rank
    FROM raw_orders
    WHERE order_id IS NOT NULL
      AND user_id  IS NOT NULL
),

-- A static rate table stands in for a daily FX feed. This is a known
-- simplification: it prices a 2024 order at today's rate, which is wrong for
-- period-over-period revenue in a currency that moved. Documented rather than
-- hidden, because the join shape is what matters here.
converted AS (
    SELECT
        r.*,
        CASE r.currency
            WHEN 'USD' THEN 1.00
            WHEN 'EUR' THEN 1.08
            WHEN 'GBP' THEN 1.27
        END AS fx_to_usd
    FROM ranked r
    WHERE r.version_rank = 1
)

SELECT
    order_id,
    user_id,
    order_ts,
    DATE(order_ts)                                                      AS order_date,
    STRFTIME('%Y-%m-01', order_ts)                                      AS order_month,
    currency,
    status,
    CAST(ROUND(gross_amount    * fx_to_usd * 100) AS INTEGER)           AS gross_usd_cents,
    CAST(ROUND(discount_amount * fx_to_usd * 100) AS INTEGER)           AS discount_usd_cents,
    CAST(ROUND(refund_amount   * fx_to_usd * 100) AS INTEGER)           AS refund_usd_cents,
    CAST(ROUND((gross_amount - discount_amount - refund_amount) * fx_to_usd * 100) AS INTEGER)
                                                                        AS net_usd_cents,
    CASE WHEN status = 'completed' THEN 1 ELSE 0 END                    AS is_successful,
    CASE WHEN refund_amount > 0    THEN 1 ELSE 0 END                    AS is_refunded
FROM converted
WHERE fx_to_usd IS NOT NULL     -- an unknown currency is caught by a test, not silently zeroed
  AND status <> 'failed'

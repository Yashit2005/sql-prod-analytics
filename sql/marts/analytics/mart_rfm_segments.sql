-- model: mart_rfm_segments
-- materialized: table
-- depends_on: fct_orders, dim_user
-- index: segment
-- index: user_id
-- tags: analytics, segmentation
-- description: RFM scoring with NTILE(5) quintiles over recency, frequency and monetary value, rolled into named segments.

-- Recency is measured against the last day present in the data, never against
-- CURRENT_DATE. A model that reads the wall clock produces different numbers
-- every day it is rebuilt from the same source data, which makes it impossible
-- to tell a real behaviour change from a rebuild.
WITH reference AS (
    SELECT MAX(order_date) AS as_of_date FROM fct_orders
),

per_user AS (
    SELECT
        o.user_id,
        MAX(o.order_date)                                                       AS last_order_date,
        CAST(JULIANDAY((SELECT as_of_date FROM reference))
             - JULIANDAY(MAX(o.order_date)) AS INTEGER)                         AS recency_days,
        COUNT(*)                                                                AS frequency,
        SUM(o.net_usd_cents)                                                    AS monetary_cents
    FROM fct_orders o
    WHERE o.is_refunded = 0
    GROUP BY o.user_id
),

scored AS (
    SELECT
        p.*,
        -- Recency is reversed: fewer days since the last order is a better
        -- score, so the quintile is taken over descending recency.
        NTILE(5) OVER (ORDER BY recency_days DESC)      AS r_score,
        NTILE(5) OVER (ORDER BY frequency ASC)          AS f_score,
        NTILE(5) OVER (ORDER BY monetary_cents ASC)     AS m_score
    FROM per_user p
)

SELECT
    s.user_id,
    u.acquisition_channel,
    u.country,
    u.signup_month                                          AS cohort_month,
    s.last_order_date,
    s.recency_days,
    s.frequency,
    s.monetary_cents,
    s.r_score,
    s.f_score,
    s.m_score,
    s.r_score + s.f_score + s.m_score                       AS rfm_total,
    CAST(s.r_score AS TEXT) || CAST(s.f_score AS TEXT) || CAST(s.m_score AS TEXT) AS rfm_cell,
    CASE
        WHEN s.r_score >= 4 AND s.f_score >= 4 AND s.m_score >= 4 THEN 'champion'
        WHEN s.r_score >= 4 AND s.f_score >= 3                    THEN 'loyal'
        WHEN s.r_score >= 4                                       THEN 'promising'
        WHEN s.r_score = 3  AND s.f_score >= 3                    THEN 'needs_attention'
        WHEN s.r_score <= 2 AND s.f_score >= 4                    THEN 'at_risk'
        WHEN s.r_score <= 2 AND s.m_score >= 4                    THEN 'cant_lose_them'
        WHEN s.r_score <= 2                                       THEN 'hibernating'
        ELSE 'regular'
    END                                                     AS segment
FROM scored s
JOIN dim_user u ON u.user_id = s.user_id

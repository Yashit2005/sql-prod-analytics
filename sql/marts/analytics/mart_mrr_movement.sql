-- model: mart_mrr_movement
-- materialized: table
-- depends_on: fct_subscription_months, dim_date
-- index: month_start
-- tags: analytics, revenue
-- description: Monthly MRR waterfall - new, expansion, contraction, churn and reactivation - reconciled so that opening + movement = closing, exactly.

-- The whole point of a waterfall is that it *ties out*. Every dollar of change
-- between last month's closing MRR and this month's is attributed to exactly
-- one bucket, and `reconciliation_gap_cents` is carried as a column so the
-- claim is testable rather than asserted (assert_mrr_waterfall_ties_out).
--
-- The classification is per user, per month, from the pair (previous MRR,
-- current MRR):
--
--     prev = 0, curr > 0, first ever month  -> new
--     prev = 0, curr > 0, seen before       -> reactivation
--     prev > 0, curr > prev                 -> expansion  (delta only)
--     prev > 0, 0 < curr < prev             -> contraction(delta only)
--     prev > 0, curr = 0                    -> churn      (-prev)
WITH month_spine AS (
    SELECT DISTINCT month_start, month_index FROM dim_date
),

user_bounds AS (
    SELECT
        user_id,
        MIN(month_index) AS first_month_index,
        MAX(month_index) AS last_month_index
    FROM fct_subscription_months
    GROUP BY user_id
),

-- Each user gets a dense row per month from their first subscribed month to one
-- month past their last. That extra trailing month is where churn is recorded:
-- without it, a user who cancels in the final month never produces a churn row.
user_months AS (
    SELECT
        b.user_id,
        m.month_start,
        m.month_index,
        b.first_month_index
    FROM user_bounds b
    JOIN month_spine m
      ON m.month_index BETWEEN b.first_month_index AND b.last_month_index + 1
),

with_mrr AS (
    SELECT
        um.user_id,
        um.month_start,
        um.month_index,
        um.first_month_index,
        COALESCE(f.mrr_cents, 0)                                        AS mrr_cents,
        COALESCE(LAG(COALESCE(f.mrr_cents, 0)) OVER (
            PARTITION BY um.user_id ORDER BY um.month_index
        ), 0)                                                           AS prev_mrr_cents
    FROM user_months um
    LEFT JOIN fct_subscription_months f
           ON f.user_id     = um.user_id
          AND f.month_index = um.month_index
),

classified AS (
    SELECT
        month_start,
        month_index,
        user_id,
        mrr_cents,
        prev_mrr_cents,
        CASE
            WHEN prev_mrr_cents = 0 AND mrr_cents > 0
                 AND month_index = first_month_index          THEN 'new'
            WHEN prev_mrr_cents = 0 AND mrr_cents > 0          THEN 'reactivation'
            WHEN prev_mrr_cents > 0 AND mrr_cents > prev_mrr_cents THEN 'expansion'
            WHEN prev_mrr_cents > 0 AND mrr_cents > 0
                 AND mrr_cents < prev_mrr_cents                THEN 'contraction'
            WHEN prev_mrr_cents > 0 AND mrr_cents = 0          THEN 'churn'
            ELSE 'unchanged'
        END                                                    AS movement_type
    FROM with_mrr
),

monthly AS (
    SELECT
        month_start,
        month_index,
        SUM(mrr_cents)                                                          AS closing_mrr_cents,
        SUM(prev_mrr_cents)                                                     AS opening_mrr_cents,
        SUM(CASE WHEN movement_type = 'new'          THEN mrr_cents ELSE 0 END) AS new_mrr_cents,
        SUM(CASE WHEN movement_type = 'reactivation' THEN mrr_cents ELSE 0 END) AS reactivation_mrr_cents,
        SUM(CASE WHEN movement_type = 'expansion'
                 THEN mrr_cents - prev_mrr_cents ELSE 0 END)                    AS expansion_mrr_cents,
        SUM(CASE WHEN movement_type = 'contraction'
                 THEN mrr_cents - prev_mrr_cents ELSE 0 END)                    AS contraction_mrr_cents,
        SUM(CASE WHEN movement_type = 'churn'        THEN -prev_mrr_cents ELSE 0 END) AS churned_mrr_cents,
        COUNT(DISTINCT CASE WHEN mrr_cents > 0 THEN user_id END)                AS paying_users,
        COUNT(DISTINCT CASE WHEN movement_type = 'new'   THEN user_id END)      AS new_customers,
        COUNT(DISTINCT CASE WHEN movement_type = 'churn' THEN user_id END)      AS churned_customers
    FROM classified
    GROUP BY month_start, month_index
)

SELECT
    month_start,
    opening_mrr_cents,
    new_mrr_cents,
    expansion_mrr_cents,
    reactivation_mrr_cents,
    contraction_mrr_cents,
    churned_mrr_cents,
    closing_mrr_cents,
    new_mrr_cents + expansion_mrr_cents + reactivation_mrr_cents
        + contraction_mrr_cents + churned_mrr_cents                     AS net_new_mrr_cents,
    -- Must be zero for every month. Kept as a column so the reconciliation is
    -- a test, not a promise.
    closing_mrr_cents - opening_mrr_cents
        - (new_mrr_cents + expansion_mrr_cents + reactivation_mrr_cents
           + contraction_mrr_cents + churned_mrr_cents)                 AS reconciliation_gap_cents,
    paying_users,
    new_customers,
    churned_customers,
    CASE WHEN opening_mrr_cents > 0
         THEN ROUND(-100.0 * churned_mrr_cents / opening_mrr_cents, 2) END AS gross_revenue_churn_pct,
    CASE WHEN opening_mrr_cents > 0
         THEN ROUND(100.0 * (expansion_mrr_cents + contraction_mrr_cents + churned_mrr_cents)
                    / opening_mrr_cents + 100.0, 2) END                  AS net_revenue_retention_pct,
    -- SaaS quick ratio: growth bought per dollar lost. Below 1 the business is
    -- shrinking even while it signs new customers.
    CASE WHEN (churned_mrr_cents + contraction_mrr_cents) < 0
         THEN ROUND(1.0 * (new_mrr_cents + expansion_mrr_cents + reactivation_mrr_cents)
                    / -(churned_mrr_cents + contraction_mrr_cents), 2) END AS quick_ratio
FROM monthly
ORDER BY month_start

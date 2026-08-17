-- test: assert_mrr_waterfall_ties_out
-- model: mart_mrr_movement
-- severity: error
-- description: The core accounting identity of the MRR waterfall: opening + new + expansion + reactivation + contraction + churn must equal closing, for every month, to the cent. A waterfall that does not reconcile is a chart, not a report.

SELECT
    month_start,
    opening_mrr_cents,
    closing_mrr_cents,
    net_new_mrr_cents,
    reconciliation_gap_cents
FROM mart_mrr_movement
WHERE reconciliation_gap_cents <> 0

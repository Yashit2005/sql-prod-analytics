-- test: assert_mrr_movement_signs
-- model: mart_mrr_movement
-- severity: error
-- description: Sign discipline in the waterfall. New, expansion and reactivation are additions and must be >= 0; contraction and churn are subtractions and must be <= 0. A sign error still reconciles arithmetically while telling the exact opposite story.

SELECT month_start, new_mrr_cents, expansion_mrr_cents, reactivation_mrr_cents,
       contraction_mrr_cents, churned_mrr_cents
FROM mart_mrr_movement
WHERE new_mrr_cents           < 0
   OR expansion_mrr_cents     < 0
   OR reactivation_mrr_cents  < 0
   OR contraction_mrr_cents   > 0
   OR churned_mrr_cents       > 0

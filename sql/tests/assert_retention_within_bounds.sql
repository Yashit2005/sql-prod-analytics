-- test: assert_retention_within_bounds
-- model: mart_cohort_retention
-- severity: error
-- description: Retained users can never exceed the cohort that produced them. A value above 100% means cohort size and activity were counted over different user sets, which is the classic symptom of a cohort join that fans out.

SELECT cohort_month, month_number, cohort_users, retained_users, retention_pct
FROM mart_cohort_retention
WHERE retention_pct > 100.0
   OR retention_pct < 0.0
   OR retained_users > cohort_users

-- test: assert_month_zero_retention_is_complete
-- model: mart_cohort_retention
-- severity: warn
-- description: Month 0 retention should sit close to 100% by construction, since a signup month is definitionally a month in which the user was active. A cohort well below that means users are signing up and never producing a single event, which is a product finding rather than a bug, so this warns instead of failing the build.

SELECT cohort_month, cohort_users, retained_users, retention_pct
FROM mart_cohort_retention
WHERE month_number = 0
  AND retention_pct < 90.0

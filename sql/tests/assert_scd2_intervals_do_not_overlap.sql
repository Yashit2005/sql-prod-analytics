-- test: assert_scd2_intervals_do_not_overlap
-- model: dim_user_plan_scd2
-- severity: error
-- description: The validity intervals of a type 2 dimension must partition time, not overlap it. Overlapping intervals are the failure mode that makes a point-in-time join fan out, and it stays invisible in row counts until revenue is double counted.

-- The window function has to be computed in a CTE and filtered in the outer
-- query. A window function is not allowed in WHERE in any SQL dialect, because
-- WHERE is evaluated before the window frame exists.
WITH intervals AS (
    SELECT
        user_id,
        plan_version,
        plan,
        valid_from,
        valid_to,
        LEAD(valid_from) OVER (PARTITION BY user_id ORDER BY valid_from) AS next_valid_from
    FROM dim_user_plan_scd2
)

SELECT user_id, plan_version, plan, valid_from, valid_to, next_valid_from
FROM intervals
WHERE next_valid_from IS NOT NULL
  AND valid_to > next_valid_from

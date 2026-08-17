-- test: unique__dim_user_plan_scd2__current_row
-- model: dim_user_plan_scd2
-- severity: error
-- description: A type 2 dimension may have at most one open row per entity. Two current rows means a point-in-time join returns two matches and duplicates the fact row it was enriching.

SELECT user_id, COUNT(*) AS current_rows
FROM dim_user_plan_scd2
WHERE is_current = 1
GROUP BY user_id
HAVING COUNT(*) > 1

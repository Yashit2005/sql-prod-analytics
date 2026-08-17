-- test: unique__dim_user__user_id
-- model: dim_user
-- severity: error
-- description: dim_user joins three one-to-many facts. If any of them is joined without being pre-aggregated to user grain, the row count fans out and every SUM built on this table inflates. This is the cheapest possible guard against that.

SELECT user_id, COUNT(*) AS duplicate_rows
FROM dim_user
GROUP BY user_id
HAVING COUNT(*) > 1

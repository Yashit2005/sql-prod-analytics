-- test: unique__stg_users__user_id
-- model: stg_users
-- severity: error
-- description: stg_users must be exactly one row per user. Upstream lands a corrected row for ~0.8% of users, so this fails immediately if the deduplication window is dropped.

SELECT user_id, COUNT(*) AS duplicate_rows
FROM stg_users
GROUP BY user_id
HAVING COUNT(*) > 1

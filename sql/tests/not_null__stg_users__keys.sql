-- test: not_null__stg_users__keys
-- model: stg_users
-- severity: error
-- description: Primary key, signup timestamp and derived cohort month must never be NULL -- a NULL cohort silently disappears from every cohort report rather than showing up as an error.

SELECT user_id, signup_at, signup_month, country
FROM stg_users
WHERE user_id      IS NULL
   OR signup_at    IS NULL
   OR signup_month IS NULL
   OR country      IS NULL

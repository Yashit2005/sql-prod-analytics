-- test: unique__fct_subscription_months__grain
-- model: fct_subscription_months
-- severity: error
-- description: Exactly one subscription snapshot per user per month. Overlapping billing terms would otherwise count a user's MRR twice in the same month and inflate the entire waterfall.

SELECT user_id, month_start, COUNT(*) AS snapshots
FROM fct_subscription_months
GROUP BY user_id, month_start
HAVING COUNT(*) > 1

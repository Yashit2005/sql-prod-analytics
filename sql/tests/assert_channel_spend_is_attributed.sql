-- test: assert_channel_spend_is_attributed
-- model: mart_channel_performance
-- severity: error
-- description: Every cent of paid media spend must land against a cohort in the performance mart. Spend that fails to join, because the ad platform spells a channel differently from the app SDK, disappears silently and makes every paid channel look cheaper than it is.

SELECT
    (SELECT SUM(spend_usd_cents) FROM stg_marketing_spend)      AS source_spend_cents,
    (SELECT SUM(spend_cents)     FROM mart_channel_performance) AS attributed_spend_cents
WHERE (SELECT SUM(spend_usd_cents) FROM stg_marketing_spend)
   <> (SELECT SUM(spend_cents)     FROM mart_channel_performance)

-- model: stg_marketing_spend
-- materialized: table
-- depends_on: raw_marketing_spend
-- index: spend_date, channel
-- tags: staging, fact
-- description: Daily paid-media spend by channel, normalised onto the same channel vocabulary the user table uses.

-- The ad platforms and the app SDK disagree about how to spell a channel
-- ('Paid-Social', 'paid_social', '  paid_social '). Normalising both sides to
-- one vocabulary here is what makes the CAC join in mart_channel_performance
-- an equality join instead of a pile of CASE statements.
SELECT
    DATE(spend_date)                                        AS spend_date,
    STRFTIME('%Y-%m-01', spend_date)                        AS spend_month,
    LOWER(REPLACE(TRIM(channel), '-', '_'))                 AS channel,
    CAST(ROUND(spend_usd * 100) AS INTEGER)                 AS spend_usd_cents,
    impressions,
    clicks,
    CASE WHEN impressions > 0
         THEN ROUND(1.0 * clicks / impressions, 6) END      AS click_through_rate,
    CASE WHEN clicks > 0
         THEN CAST(ROUND(spend_usd * 100 / clicks) AS INTEGER) END AS cost_per_click_cents
FROM raw_marketing_spend
WHERE spend_date IS NOT NULL
  AND spend_usd  IS NOT NULL

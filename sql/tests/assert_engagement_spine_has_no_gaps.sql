-- test: assert_engagement_spine_has_no_gaps
-- model: mart_engagement_daily
-- severity: error
-- description: The daily series must have exactly one row per calendar day with no holes. A missing day in a time series does not look like an error on a line chart; it looks like a trend.

WITH ordered AS (
    SELECT
        date_day,
        LAG(date_day) OVER (ORDER BY date_day) AS previous_day
    FROM mart_engagement_daily
)

SELECT
    date_day,
    previous_day,
    CAST(JULIANDAY(date_day) - JULIANDAY(previous_day) AS INTEGER) AS day_gap
FROM ordered
WHERE previous_day IS NOT NULL
  AND JULIANDAY(date_day) - JULIANDAY(previous_day) <> 1

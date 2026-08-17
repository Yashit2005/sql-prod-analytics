-- model: mart_engagement_daily
-- materialized: table
-- depends_on: fct_events, dim_date
-- index: date_day
-- tags: analytics, engagement
-- description: DAU / WAU / MAU on a gapless date spine, plus the DAU-over-MAU stickiness ratio and a 7-day smoothed DAU.

-- Rolling distinct counts are the expensive part of any engagement mart and
-- cannot be done with a plain window function: COUNT(DISTINCT) is not a window
-- aggregate, because a sliding window would have to remember the whole set of
-- ids, not a running total. The workable shape is a range join from the date
-- spine back over a compact (user, date) table -- which is why `daily_active`
-- is built first and kept as narrow as possible. It is also the model that
-- benefits most from an index on the join column; the numbers are in
-- `analytics/profile.py`.
WITH daily_active AS (
    SELECT DISTINCT event_date, user_id
    FROM fct_events
),

rolling AS (
    SELECT
        d.date_day,
        COUNT(DISTINCT CASE WHEN a.event_date = d.date_day THEN a.user_id END)  AS dau,
        COUNT(DISTINCT CASE WHEN a.event_date > DATE(d.date_day, '-7 day')
                            THEN a.user_id END)                                 AS wau,
        COUNT(DISTINCT a.user_id)                                               AS mau
    FROM dim_date d
    LEFT JOIN daily_active a
           ON a.event_date <= d.date_day
          AND a.event_date >  DATE(d.date_day, '-28 day')
    GROUP BY d.date_day
),

sessions_daily AS (
    SELECT event_date, COUNT(DISTINCT session_id) AS sessions, COUNT(*) AS events
    FROM fct_events
    GROUP BY event_date
)

SELECT
    r.date_day,
    r.dau,
    r.wau,
    r.mau,
    COALESCE(s.sessions, 0)                                             AS sessions,
    COALESCE(s.events, 0)                                               AS events,
    CASE WHEN r.dau > 0 THEN ROUND(1.0 * COALESCE(s.sessions, 0) / r.dau, 3) END
                                                                        AS sessions_per_dau,
    -- Stickiness. Roughly "on how many days of a 28-day month does a monthly
    -- active user show up"; a consumer product living above ~0.20 is healthy.
    CASE WHEN r.mau > 0 THEN ROUND(1.0 * r.dau / r.mau, 4) END          AS dau_over_mau,
    CASE WHEN r.wau > 0 THEN ROUND(1.0 * r.dau / r.wau, 4) END          AS dau_over_wau,
    ROUND(AVG(1.0 * r.dau) OVER (
        ORDER BY r.date_day ROWS BETWEEN 6 PRECEDING AND CURRENT ROW
    ), 1)                                                               AS dau_7d_avg,
    -- The first 27 days of the series have an incomplete 28-day lookback, so
    -- MAU there is structurally understated. Flagged, not silently plotted.
    CASE WHEN JULIANDAY(r.date_day)
              - JULIANDAY((SELECT MIN(date_day) FROM dim_date)) >= 27
         THEN 1 ELSE 0 END                                              AS mau_window_complete
FROM rolling r
LEFT JOIN sessions_daily s ON s.event_date = r.date_day
ORDER BY r.date_day

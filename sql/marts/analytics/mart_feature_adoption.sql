-- model: mart_feature_adoption
-- materialized: table
-- depends_on: fct_events, dim_date
-- index: week_start, feature
-- tags: analytics, product
-- description: Weekly adoption of each feature surface as a share of that week's active users, plus cumulative unique reach since launch.

-- Adoption has to be a *rate*, not a count. A feature whose weekly user count is
-- climbing while the product grows faster is losing ground, and the raw count
-- hides that completely. The denominator here is weekly active users, computed
-- from the same event table in the same model so the two can never drift apart.
WITH weekly_active AS (
    SELECT
        d.week_start,
        COUNT(DISTINCT e.user_id) AS weekly_active_users
    FROM fct_events e
    JOIN dim_date d ON d.date_day = e.event_date
    GROUP BY d.week_start
),

feature_weekly AS (
    SELECT
        d.week_start,
        e.event_name            AS feature,
        COUNT(DISTINCT e.user_id) AS adopters,
        COUNT(*)                AS uses,
        MIN(e.event_date)       AS first_use_date
    FROM fct_events e
    JOIN dim_date d ON d.date_day = e.event_date
    WHERE e.is_feature_event = 1
    GROUP BY d.week_start, e.event_name
),

launch AS (
    SELECT feature, MIN(week_start) AS launch_week
    FROM feature_weekly
    GROUP BY feature
)

SELECT
    f.week_start,
    f.feature,
    f.adopters,
    f.uses,
    w.weekly_active_users,
    ROUND(100.0 * f.adopters / w.weekly_active_users, 2)                 AS adoption_rate_pct,
    ROUND(1.0 * f.uses / f.adopters, 2)                                  AS uses_per_adopter,
    l.launch_week,
    CAST((JULIANDAY(f.week_start) - JULIANDAY(l.launch_week)) / 7 AS INTEGER) AS weeks_since_launch,
    -- Running peak adoption, so a feature that has already rolled over is
    -- visible against its own high-water mark rather than only in hindsight.
    ROUND(MAX(100.0 * f.adopters / w.weekly_active_users) OVER (
        PARTITION BY f.feature ORDER BY f.week_start
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ), 2)                                                                AS peak_adoption_rate_pct
FROM feature_weekly f
JOIN weekly_active w ON w.week_start = f.week_start
JOIN launch l        ON l.feature    = f.feature
ORDER BY f.feature, f.week_start

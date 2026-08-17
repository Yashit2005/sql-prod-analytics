-- model: fct_sessions
-- materialized: table
-- depends_on: fct_events, dim_user
-- index: user_id, session_start_ts
-- index: session_date
-- tags: core, fact
-- description: One row per session with duration, depth, deepest funnel step reached and conversion flag.

SELECT
    e.session_id,
    e.user_id,
    u.acquisition_channel,
    u.channel_group,
    u.country,
    MIN(e.event_ts)                                         AS session_start_ts,
    MAX(e.event_ts)                                         AS session_end_ts,
    DATE(MIN(e.event_ts))                                   AS session_date,
    STRFTIME('%Y-%m-01', MIN(e.event_ts))                   AS session_month,
    -- A single-event session has zero duration by construction, not by error;
    -- median session length is reported over multi-event sessions downstream
    -- for exactly this reason.
    CAST(ROUND((JULIANDAY(MAX(e.event_ts)) - JULIANDAY(MIN(e.event_ts))) * 86400) AS INTEGER)
                                                            AS duration_seconds,
    COUNT(*)                                                AS event_count,
    COUNT(DISTINCT e.event_name)                            AS distinct_event_count,
    MIN(e.platform)                                         AS platform,
    MIN(e.days_since_signup)                                AS days_since_signup,
    COALESCE(MAX(e.funnel_step), 0)                         AS deepest_funnel_step,
    MAX(CASE WHEN e.event_name = 'purchase'       THEN 1 ELSE 0 END) AS converted,
    MAX(CASE WHEN e.event_name = 'add_to_cart'    THEN 1 ELSE 0 END) AS reached_cart,
    MAX(CASE WHEN e.event_name = 'start_checkout' THEN 1 ELSE 0 END) AS reached_checkout,
    MAX(e.is_feature_event)                                 AS used_feature,
    CASE WHEN COUNT(*) = 1 THEN 1 ELSE 0 END                AS is_bounce
FROM fct_events e
JOIN dim_user u ON u.user_id = e.user_id
GROUP BY e.session_id, e.user_id, u.acquisition_channel, u.channel_group, u.country

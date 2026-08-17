-- model: mart_funnel
-- materialized: table
-- depends_on: fct_events, fct_sessions
-- index: segment, step_number
-- tags: analytics, funnel
-- description: Session-scoped purchase funnel, overall and split by channel group, with step-over-step and top-of-funnel conversion.

-- Scope matters more than the SQL here. This funnel is *session-scoped*: a user
-- who browses on Monday and buys on Thursday counts as a drop-off on Monday and
-- a partial funnel on Thursday. That is the honest reading for a checkout
-- funnel, where the question is "did this visit convert". A user-scoped funnel
-- over a 7-day window answers a different question and would give a higher,
-- flattering number -- so the choice is named rather than left implicit.
WITH steps(step_number, step_name) AS (
    VALUES (1, 'app_open'), (2, 'view_item'), (3, 'add_to_cart'),
           (4, 'start_checkout'), (5, 'purchase')
),

-- Flatten each session into five boolean columns. One pass over fct_events,
-- no self-joins, no correlated subqueries.
session_steps AS (
    SELECT
        e.session_id,
        MAX(CASE WHEN e.funnel_step = 1 THEN 1 ELSE 0 END) AS hit_1,
        MAX(CASE WHEN e.funnel_step = 2 THEN 1 ELSE 0 END) AS hit_2,
        MAX(CASE WHEN e.funnel_step = 3 THEN 1 ELSE 0 END) AS hit_3,
        MAX(CASE WHEN e.funnel_step = 4 THEN 1 ELSE 0 END) AS hit_4,
        MAX(CASE WHEN e.funnel_step = 5 THEN 1 ELSE 0 END) AS hit_5
    FROM fct_events e
    WHERE e.funnel_step IS NOT NULL
    GROUP BY e.session_id
),

-- The overall funnel and the per-channel funnels are the same aggregation over
-- two different grains, so they are unioned into one long table instead of
-- being written twice.
segmented AS (
    SELECT 'all' AS segment, ss.*
    FROM session_steps ss
    UNION ALL
    SELECT s.channel_group AS segment, ss.*
    FROM session_steps ss
    JOIN fct_sessions s ON s.session_id = ss.session_id
),

aggregated AS (
    SELECT
        segment,
        COUNT(*)     AS sessions,
        SUM(hit_1)   AS n_1,
        SUM(hit_2)   AS n_2,
        SUM(hit_3)   AS n_3,
        SUM(hit_4)   AS n_4,
        SUM(hit_5)   AS n_5
    FROM segmented
    GROUP BY segment
),

-- Unpivot the five columns back into five rows by cross-joining the step list.
unpivoted AS (
    SELECT
        a.segment,
        s.step_number,
        s.step_name,
        CASE s.step_number
            WHEN 1 THEN a.n_1 WHEN 2 THEN a.n_2 WHEN 3 THEN a.n_3
            WHEN 4 THEN a.n_4 WHEN 5 THEN a.n_5
        END AS sessions_reached
    FROM aggregated a
    CROSS JOIN steps s
)

SELECT
    segment,
    step_number,
    step_name,
    sessions_reached,
    FIRST_VALUE(sessions_reached) OVER w                                    AS top_of_funnel,
    LAG(sessions_reached) OVER w                                            AS previous_step_sessions,
    ROUND(100.0 * sessions_reached / LAG(sessions_reached) OVER w, 2)       AS step_conversion_pct,
    ROUND(100.0 * sessions_reached / FIRST_VALUE(sessions_reached) OVER w, 2) AS cumulative_conversion_pct,
    LAG(sessions_reached) OVER w - sessions_reached                         AS sessions_lost
FROM unpivoted
WINDOW w AS (PARTITION BY segment ORDER BY step_number)
ORDER BY segment, step_number

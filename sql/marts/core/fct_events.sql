-- model: fct_events
-- materialized: table
-- depends_on: stg_events
-- index: session_id
-- index: user_id, event_ts
-- index: event_name, event_date
-- index: funnel_step
-- tags: core, fact
-- description: Event fact with a sessionised session_id and the purchase-funnel step index attached. Sessions are cut on a 30-minute inactivity gap.

-- Sessionisation without a sessions table from the client SDK. Three window
-- passes, no self-join:
--
--   1. LAG() the previous event timestamp per user to get the inactivity gap.
--   2. Flag a row as a session start when that gap exceeds the threshold
--      (or when it is the user's first event and the gap is NULL).
--   3. A running SUM() of that flag numbers the sessions -- the standard
--      "gaps and islands" trick. The running sum is monotonic per user, so
--      every row between two starts inherits the same session number.
--
-- The 30-minute threshold is a convention inherited from web analytics, not a
-- law. It is stated once, here, so that changing it changes every downstream
-- session metric consistently.
WITH with_gap AS (
    SELECT
        event_id,
        user_id,
        event_ts,
        event_date,
        event_month,
        event_name,
        platform,
        app_version,
        days_since_signup,
        -- Rounded once, here, and then used for BOTH the session-start decision
        -- and the published column. Comparing the raw JULIANDAY difference while
        -- publishing a rounded copy is how a gap of exactly 30 minutes ends up
        -- flagged as a new session in the data and as a violation in the test:
        -- the float is 30.000000001 and the column says 30.0.
        ROUND((JULIANDAY(event_ts) - JULIANDAY(LAG(event_ts) OVER w)) * 1440.0, 3)
            AS minutes_since_prev_event
    FROM stg_events
    WINDOW w AS (PARTITION BY user_id ORDER BY event_ts, event_id)
),

session_starts AS (
    SELECT
        with_gap.*,
        CASE
            WHEN minutes_since_prev_event IS NULL THEN 1
            WHEN minutes_since_prev_event > 30    THEN 1
            ELSE 0
        END AS is_session_start
    FROM with_gap
),

sessionised AS (
    SELECT
        session_starts.*,
        SUM(is_session_start) OVER (
            PARTITION BY user_id
            ORDER BY event_ts, event_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS session_seq
    FROM session_starts
)

SELECT
    event_id,
    user_id,
    user_id || '-s' || session_seq              AS session_id,
    session_seq,
    event_ts,
    event_date,
    event_month,
    event_name,
    platform,
    app_version,
    days_since_signup,
    is_session_start,
    minutes_since_prev_event,
    -- Funnel position is defined once, in the model, rather than being
    -- re-declared by every analyst who writes a funnel query.
    CASE event_name
        WHEN 'app_open'       THEN 1
        WHEN 'view_item'      THEN 2
        WHEN 'add_to_cart'    THEN 3
        WHEN 'start_checkout' THEN 4
        WHEN 'purchase'       THEN 5
    END                                         AS funnel_step,
    CASE WHEN event_name LIKE 'feature\_%' ESCAPE '\' THEN 1 ELSE 0 END AS is_feature_event
FROM sessionised

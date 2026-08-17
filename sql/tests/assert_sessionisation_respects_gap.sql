-- test: assert_sessionisation_respects_gap
-- model: fct_events
-- severity: error
-- description: The two halves of the sessionisation contract, tested together: no event may sit inside a session more than 30 minutes after the previous one, and no new session may start after a gap of 30 minutes or less. Testing only the first half would pass a model that started a new session on every single event.

SELECT
    event_id,
    user_id,
    session_id,
    minutes_since_prev_event,
    is_session_start,
    CASE WHEN is_session_start = 0 THEN 'gap inside session' ELSE 'session split too early' END AS violation
FROM fct_events
WHERE (is_session_start = 0 AND minutes_since_prev_event > 30)
   OR (is_session_start = 1 AND minutes_since_prev_event IS NOT NULL
       AND minutes_since_prev_event <= 30)

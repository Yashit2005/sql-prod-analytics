-- test: assert_no_orphan_sessions
-- model: fct_sessions
-- severity: error
-- description: Every session in fct_sessions must be reconstructable from fct_events and vice versa. A mismatch means the aggregate and the grain have drifted -- usually because a filter was added to one and not the other.

SELECT 'in_events_not_sessions' AS direction, e.session_id
FROM (SELECT DISTINCT session_id FROM fct_events) e
LEFT JOIN fct_sessions s ON s.session_id = e.session_id
WHERE s.session_id IS NULL

UNION ALL

SELECT 'in_sessions_not_events', s.session_id
FROM fct_sessions s
LEFT JOIN (SELECT DISTINCT session_id FROM fct_events) e ON e.session_id = s.session_id
WHERE e.session_id IS NULL

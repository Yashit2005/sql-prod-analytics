-- test: unique__fct_sessions__session_id
-- model: fct_sessions
-- severity: error
-- description: Session id is the grain of fct_sessions. Since the id is synthesised from a running sum inside fct_events, a duplicate here means the sessionisation window lost its ordering.

SELECT session_id, COUNT(*) AS duplicate_rows
FROM fct_sessions
GROUP BY session_id
HAVING COUNT(*) > 1

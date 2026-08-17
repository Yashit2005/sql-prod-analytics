-- test: unique__stg_events__event_id
-- model: stg_events
-- severity: error
-- description: The event transport is at-least-once, so raw_events contains redeliveries. After staging, event_id is the grain and must be unique -- this is the test that proves the incremental delete+insert is not double-counting.

SELECT event_id, COUNT(*) AS duplicate_rows
FROM stg_events
GROUP BY event_id
HAVING COUNT(*) > 1

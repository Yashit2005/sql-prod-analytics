-- test: relationships__stg_events__user_id
-- model: stg_events
-- severity: error
-- description: Referential integrity. Every event must belong to a user that exists in stg_users; an orphan event means either a late-arriving user row or a join key that has drifted, and both make user-level metrics wrong in a way that averages will not reveal.

SELECT e.event_id, e.user_id
FROM stg_events e
LEFT JOIN stg_users u ON u.user_id = e.user_id
WHERE u.user_id IS NULL

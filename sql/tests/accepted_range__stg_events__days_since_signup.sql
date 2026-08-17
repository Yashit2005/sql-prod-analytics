-- test: accepted_range__stg_events__days_since_signup
-- model: stg_events
-- severity: error
-- description: No event may predate its own user's signup. Roughly 0.09% of raw events carry a device clock that is days or months behind; staging drops them at day grain and this asserts none survived.

SELECT event_id, user_id, event_date, days_since_signup
FROM stg_events
WHERE days_since_signup < 0

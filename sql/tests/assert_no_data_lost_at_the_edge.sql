-- test: assert_no_data_lost_at_the_edge
-- model: stg_events
-- severity: error
-- description: The most recent event date in staging must match the most recent date in the landing zone. This is the test that catches a broken incremental run: an off-by-one in the watermark drops the newest partition, and every dashboard simply stops at yesterday without erroring.

SELECT
    (SELECT MAX(DATE(event_ts)) FROM raw_events) AS raw_max_date,
    (SELECT MAX(event_date)     FROM stg_events) AS stg_max_date
WHERE (SELECT MAX(DATE(event_ts)) FROM raw_events)
   <> (SELECT MAX(event_date)     FROM stg_events)

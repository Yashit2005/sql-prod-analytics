-- test: assert_funnel_is_monotonic
-- model: mart_funnel
-- severity: error
-- description: Each funnel step must be reached by no more sessions than the step before it. The mart counts each step event independently rather than assuming ordering, so this is a real assertion about the client instrumentation: an SDK emitting purchase without start_checkout would break it.

SELECT segment, step_number, step_name, sessions_reached, previous_step_sessions
FROM mart_funnel
WHERE previous_step_sessions IS NOT NULL
  AND sessions_reached > previous_step_sessions

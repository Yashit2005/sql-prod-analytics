-- model: stg_experiment_assignments
-- materialized: table
-- depends_on: raw_experiment_assignments
-- index: experiment, variant
-- index: user_id
-- tags: staging, experimentation
-- description: One row per user per experiment, pinned to the FIRST variant seen. A user who appears twice keeps their original bucket.

-- Assignment must be sticky. If a user is re-bucketed mid-experiment their
-- outcome belongs to neither arm, and quietly counting them twice is how an
-- experiment platform reports a lift that does not exist. Keeping the earliest
-- assignment and testing for uniqueness downstream makes the rule enforceable
-- rather than assumed.
WITH ranked AS (
    SELECT
        LOWER(TRIM(experiment))     AS experiment,
        user_id,
        LOWER(TRIM(variant))        AS variant,
        DATETIME(assigned_ts)       AS assigned_at,
        ROW_NUMBER() OVER (
            PARTITION BY LOWER(TRIM(experiment)), user_id
            ORDER BY assigned_ts ASC, rowid ASC
        )                           AS assignment_rank
    FROM raw_experiment_assignments
    WHERE user_id IS NOT NULL
      AND variant IS NOT NULL
)

SELECT
    experiment,
    user_id,
    variant,
    assigned_at,
    DATE(assigned_at) AS assigned_date
FROM ranked
WHERE assignment_rank = 1

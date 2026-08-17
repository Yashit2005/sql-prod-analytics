-- model: dim_user_plan_scd2
-- materialized: table
-- depends_on: stg_subscriptions
-- index: user_id, valid_from
-- index: is_current
-- tags: core, dimension, scd
-- description: Slowly changing dimension (type 2) over a user's plan. Answers "which plan was this user on when that order happened", not just "which plan are they on now".

-- Type 2 exists to make history queryable. If `dim_user.plan` simply held the
-- current plan, then re-running last quarter's revenue-by-plan report today
-- would silently re-attribute every order of every user who has upgraded
-- since. With validity intervals, the join becomes
--     ON o.order_ts >= s.valid_from AND o.order_ts < s.valid_to
-- and last quarter's report stays reproducible forever.
WITH terms AS (
    SELECT
        user_id,
        plan,
        mrr_cents,
        started_at,
        ended_at,
        end_reason,
        LEAD(started_at) OVER (PARTITION BY user_id ORDER BY started_at) AS next_started_at
    FROM stg_subscriptions
),

intervals AS (
    SELECT
        user_id,
        plan,
        mrr_cents,
        end_reason,
        started_at AS valid_from,
        -- Close the interval at whichever comes first: the recorded end of the
        -- term, or the start of the next one. Open terms run to a sentinel far
        -- future date so that a BETWEEN join never has to special-case NULL.
        COALESCE(
            CASE
                WHEN ended_at IS NOT NULL AND next_started_at IS NOT NULL
                    THEN MIN(ended_at, next_started_at)
                ELSE COALESCE(ended_at, next_started_at)
            END,
            '9999-12-31 00:00:00'
        ) AS valid_to
    FROM terms
)

SELECT
    user_id || ':' || ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY valid_from) AS plan_version_key,
    user_id,
    ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY valid_from)     AS plan_version,
    plan,
    mrr_cents,
    end_reason,
    valid_from,
    valid_to,
    CASE WHEN valid_to = '9999-12-31 00:00:00' THEN 1 ELSE 0 END     AS is_current,
    -- A user can leave and come back; the gap between the previous term's end
    -- and this one's start is what separates a win-back from an upgrade.
    LAG(valid_to) OVER (PARTITION BY user_id ORDER BY valid_from)    AS previous_valid_to
FROM intervals
WHERE valid_to > valid_from

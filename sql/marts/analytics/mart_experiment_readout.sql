-- model: mart_experiment_readout
-- materialized: table
-- depends_on: stg_experiment_assignments, fct_events, dim_user
-- index: experiment, variant
-- tags: analytics, experimentation
-- description: Intention-to-treat A/B readout - conversion by variant, absolute and relative lift, a two-proportion z-test with a 95% interval, and a sample-ratio-mismatch check. The normal tail is computed in SQL.

-- Four decisions carry this readout, and each is the kind of thing that turns a
-- non-result into a "win" if it is got wrong:
--
--   1. **Intention to treat.** Everyone assigned is analysed, including users
--      who never reached checkout. Filtering down to "users who saw the new
--      screen" conditions on a post-assignment behaviour and re-introduces
--      exactly the selection bias randomisation removed.
--   2. **A fixed 14-day window per user.** Conversion is counted in the 14 days
--      after that user's own assignment. Using a calendar cutoff instead would
--      give early-assigned users more time to convert than late ones, and since
--      assignment is time-ordered that bias is not symmetric between arms.
--   3. **Censoring.** Users assigned in the final 14 days of the data have not
--      finished their window and are excluded rather than counted as failures.
--   4. **SRM before lift.** If the arms are not split in the ratio the assigner
--      promised, the randomisation is broken and the lift is uninterpretable --
--      so the split is tested first, and a failing SRM invalidates the row.
WITH data_edge AS (
    SELECT MAX(event_ts) AS last_event_ts FROM fct_events
),

eligible AS (
    SELECT a.experiment, a.user_id, a.variant, a.assigned_at
    FROM stg_experiment_assignments a
    CROSS JOIN data_edge d
    WHERE DATETIME(a.assigned_at, '+14 day') <= d.last_event_ts
),

outcomes AS (
    SELECT
        e.experiment,
        e.variant,
        e.user_id,
        MAX(CASE WHEN ev.event_name = 'purchase' THEN 1 ELSE 0 END)  AS converted,
        COUNT(ev.event_id)                                           AS purchase_events
    FROM eligible e
    LEFT JOIN fct_events ev
           ON ev.user_id    = e.user_id
          AND ev.event_name = 'purchase'
          AND ev.event_ts  >= e.assigned_at
          AND ev.event_ts   < DATETIME(e.assigned_at, '+14 day')
    GROUP BY e.experiment, e.variant, e.user_id
),

per_variant AS (
    SELECT
        experiment,
        variant,
        COUNT(*)                                        AS users,
        SUM(converted)                                  AS conversions,
        1.0 * SUM(converted) / COUNT(*)                 AS conversion_rate
    FROM outcomes
    GROUP BY experiment, variant
),

arms AS (
    SELECT
        experiment,
        MAX(CASE WHEN variant = 'control'   THEN users            END) AS n_c,
        MAX(CASE WHEN variant = 'control'   THEN conversions      END) AS x_c,
        MAX(CASE WHEN variant = 'control'   THEN conversion_rate  END) AS p_c,
        MAX(CASE WHEN variant = 'treatment' THEN users            END) AS n_t,
        MAX(CASE WHEN variant = 'treatment' THEN conversions      END) AS x_t,
        MAX(CASE WHEN variant = 'treatment' THEN conversion_rate  END) AS p_t
    FROM per_variant
    GROUP BY experiment
),

stats AS (
    SELECT
        a.*,
        p_t - p_c                                                       AS absolute_lift,
        1.0 * (x_c + x_t) / (n_c + n_t)                                 AS pooled_rate,
        -- Pooled standard error is the right denominator for the significance
        -- test (it assumes the null, that both arms share one rate)...
        SQRT((1.0 * (x_c + x_t) / (n_c + n_t))
             * (1 - 1.0 * (x_c + x_t) / (n_c + n_t))
             * (1.0 / n_c + 1.0 / n_t))                                 AS se_pooled,
        -- ...while the unpooled error is the right one for the confidence
        -- interval, which describes the estimated difference itself. Using one
        -- for both is a common and quietly wrong shortcut.
        SQRT(p_c * (1 - p_c) / n_c + p_t * (1 - p_t) / n_t)             AS se_unpooled,
        -- Sample ratio mismatch: chi-square against the intended 50/50 split.
        (1.0 * (n_c - (n_c + n_t) / 2.0) * (n_c - (n_c + n_t) / 2.0)
             + 1.0 * (n_t - (n_c + n_t) / 2.0) * (n_t - (n_c + n_t) / 2.0))
        / ((n_c + n_t) / 2.0)                                           AS srm_chi_square
    FROM arms a
),

-- The normal tail, in SQL. Abramowitz & Stegun 7.1.26 gives erf(x) to about
-- 1.5e-7 absolute error, which is far tighter than the sampling noise in any
-- experiment this would be used on. p_two_sided = erfc(|z| / sqrt(2)); the
-- chi-square(1) tail is the same expression at x = sqrt(chi2 / 2).
tail_inputs AS (
    SELECT
        s.*,
        ABS(absolute_lift) / NULLIF(se_pooled, 0) AS z_abs,
        ABS(absolute_lift / NULLIF(se_pooled, 0)) / SQRT(2.0)   AS x_z,
        SQRT(srm_chi_square / 2.0)                              AS x_srm
    FROM stats s
),

tail_terms AS (
    SELECT
        t.*,
        1.0 / (1.0 + 0.3275911 * x_z)   AS k_z,
        1.0 / (1.0 + 0.3275911 * x_srm) AS k_srm
    FROM tail_inputs t
),

tails AS (
    SELECT
        t.*,
        ((((( 1.061405429 * k_z   - 1.453152027) * k_z   + 1.421413741) * k_z
              - 0.284496736) * k_z   + 0.254829592) * k_z)   * EXP(-x_z   * x_z)   AS p_value,
        ((((( 1.061405429 * k_srm - 1.453152027) * k_srm + 1.421413741) * k_srm
              - 0.284496736) * k_srm + 0.254829592) * k_srm) * EXP(-x_srm * x_srm) AS srm_p_value
    FROM tail_terms t
)

SELECT
    v.experiment,
    v.variant,
    CASE WHEN v.variant = 'control' THEN 1 ELSE 0 END                AS is_baseline,
    v.users,
    v.conversions,
    ROUND(100.0 * v.conversion_rate, 3)                             AS conversion_rate_pct,
    ROUND(100.0 * t.absolute_lift, 3)                               AS absolute_lift_pp,
    ROUND(100.0 * t.absolute_lift / t.p_c, 2)                       AS relative_lift_pct,
    ROUND(t.z_abs, 4)                                               AS z_score,
    ROUND(t.p_value, 6)                                             AS p_value,
    ROUND(100.0 * (t.absolute_lift - 1.959964 * t.se_unpooled), 3)  AS ci95_low_pp,
    ROUND(100.0 * (t.absolute_lift + 1.959964 * t.se_unpooled), 3)  AS ci95_high_pp,
    ROUND(100.0 * t.se_pooled, 4)                                   AS se_pooled_pp,
    ROUND(t.srm_chi_square, 4)                                      AS srm_chi_square,
    ROUND(t.srm_p_value, 4)                                         AS srm_p_value,
    CASE WHEN t.srm_p_value < 0.001 THEN 'SRM FAILED - do not read the lift'
         ELSE 'split looks random' END                              AS srm_verdict,
    CASE
        WHEN t.srm_p_value < 0.001            THEN 'invalid'
        WHEN t.p_value     < 0.05 AND t.absolute_lift > 0 THEN 'significant increase'
        WHEN t.p_value     < 0.05             THEN 'significant decrease'
        ELSE 'no significant difference'
    END                                                             AS verdict
FROM per_variant v
JOIN tails t ON t.experiment = v.experiment
ORDER BY v.experiment, v.variant

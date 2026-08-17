-- test: unique__stg_experiment_assignments__user
-- model: stg_experiment_assignments
-- severity: error
-- description: A user may hold exactly one variant per experiment. A user counted in both arms is not a data-quality nuisance, it invalidates the experiment: their outcome would be credited to treatment and control at once.

SELECT experiment, user_id, COUNT(*) AS assignments
FROM stg_experiment_assignments
GROUP BY experiment, user_id
HAVING COUNT(*) > 1

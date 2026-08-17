-- test: assert_experiment_srm
-- model: mart_experiment_readout
-- severity: warn
-- description: Sample ratio mismatch check at p < 0.001. If the arms are not split in the ratio the assigner promised, something upstream is filtering users non-randomly and the measured lift is uninterpretable regardless of its p-value. Warn rather than error, because the correct response is to investigate the assigner, not to fail the warehouse build.

SELECT experiment, variant, users, srm_chi_square, srm_p_value, srm_verdict
FROM mart_experiment_readout
WHERE srm_p_value < 0.001

-- test: assert_experiment_rates_are_probabilities
-- model: mart_experiment_readout
-- severity: error
-- description: Conversion rates must lie in [0, 100] and the p-value in [0, 1]. The normal tail is a polynomial approximation evaluated in SQL, and this is the guard that catches it being fed a NULL or a negative variance.

SELECT experiment, variant, conversion_rate_pct, p_value
FROM mart_experiment_readout
WHERE conversion_rate_pct < 0 OR conversion_rate_pct > 100
   OR p_value IS NULL OR p_value < 0 OR p_value > 1

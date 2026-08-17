-- test: assert_feature_adoption_is_a_share
-- model: mart_feature_adoption
-- severity: error
-- description: Adopters of a feature in a week cannot outnumber that week's active users. Numerator and denominator are computed in the same model from the same event table, so a violation means the two are being filtered differently.

SELECT week_start, feature, adopters, weekly_active_users, adoption_rate_pct
FROM mart_feature_adoption
WHERE adopters > weekly_active_users
   OR adoption_rate_pct > 100.0

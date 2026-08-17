-- test: assert_rfm_quintiles_are_balanced
-- model: mart_rfm_segments
-- severity: warn
-- description: NTILE(5) should split users into five roughly equal buckets. Heavy ties, such as thousands of users with exactly one order, push rows across bucket boundaries arbitrarily, so a materially uneven split is worth surfacing even though it is a property of the data rather than a defect in the model.

SELECT
    f_score,
    COUNT(*) AS users,
    ROUND(100.0 * COUNT(*) / (SELECT COUNT(*) FROM mart_rfm_segments), 2) AS pct_of_users
FROM mart_rfm_segments
GROUP BY f_score
HAVING COUNT(*) > 1.6 * (SELECT COUNT(*) FROM mart_rfm_segments) / 5.0
    OR COUNT(*) < 0.4 * (SELECT COUNT(*) FROM mart_rfm_segments) / 5.0

-- test: assert_dau_le_wau_le_mau
-- model: mart_engagement_daily
-- severity: error
-- description: Nesting invariant of active-user windows: a daily active user is by definition also weekly and monthly active. If DAU ever exceeds WAU the rolling range join has lost its bounds, and the result is a perfectly plausible looking chart of wrong numbers.

SELECT date_day, dau, wau, mau
FROM mart_engagement_daily
WHERE dau > wau
   OR wau > mau

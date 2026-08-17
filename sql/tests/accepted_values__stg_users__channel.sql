-- test: accepted_values__stg_users__channel
-- model: stg_users
-- severity: error
-- description: Acquisition channel must normalise to the known vocabulary. Upstream sends 'PAID_SOCIAL', 'paid-social' and '  paid_social '; if the normalisation in staging is weakened, this test catches the split before the CAC join silently drops half the spend.

SELECT acquisition_channel, COUNT(*) AS users
FROM stg_users
WHERE acquisition_channel NOT IN
      ('organic_search', 'paid_search', 'paid_social', 'referral', 'email', 'direct')
GROUP BY acquisition_channel

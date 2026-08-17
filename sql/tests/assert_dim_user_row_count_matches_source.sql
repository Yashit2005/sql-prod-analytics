-- test: assert_dim_user_row_count_matches_source
-- model: dim_user
-- severity: error
-- description: A dimension built with LEFT JOINs must preserve the row count of its spine exactly. Equal-and-unique is a stronger statement than unique alone: it also catches rows quietly disappearing through an accidental INNER JOIN.

SELECT
    (SELECT COUNT(*) FROM stg_users) AS stg_users_rows,
    (SELECT COUNT(*) FROM dim_user)  AS dim_user_rows
WHERE (SELECT COUNT(*) FROM stg_users) <> (SELECT COUNT(*) FROM dim_user)

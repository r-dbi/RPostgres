# Messages that contain user text must reach R verbatim,
# never interpreted as a printf format.

test_that("connection errors show the database name verbatim", {
  skip_on_cran()
  skip_if_not(postgresHasDefault())

  expect_error(
    dbConnect(Postgres(), dbname = "db%s%d%x"),
    'database "db%s%d%x" does not exist',
    fixed = TRUE
  )
})

test_that("server errors show identifiers verbatim", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  expect_error(
    dbGetQuery(con, 'SELECT * FROM "tbl%s%d%x"'),
    'relation "tbl%s%d%x" does not exist',
    fixed = TRUE
  )
  expect_error(
    dbGetQuery(con, 'SELECT "col%s%d%x" FROM (SELECT 1 AS a) AS t'),
    'column "col%s%d%x" does not exist',
    fixed = TRUE
  )
})

test_that("large object errors show the file name verbatim", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  path <- file.path(tempfile(), "file%s%d%x.txt")

  expect_error(
    dbWithTransaction(con, postgresImportLargeObject(con, path)),
    path,
    fixed = TRUE
  )

  test_file_path <- file.path(test_path(), "data", "large_object.txt")
  oid <- dbWithTransaction(con, postgresImportLargeObject(con, test_file_path))
  on.exit(
    dbExecute(con, "SELECT lo_unlink($1)", params = list(oid)),
    add = TRUE,
    after = FALSE
  )
  expect_error(
    dbWithTransaction(con, postgresExportLargeObject(con, oid, path)),
    path,
    fixed = TRUE
  )
})

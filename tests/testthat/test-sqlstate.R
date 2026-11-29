test_that("undefined table error carries SQLSTATE and classed condition", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  cnd <- tryCatch(
    dbGetQuery(con, "SELECT * FROM definitely_no_such_table_579"),
    error = function(e) e
  )
  expect_s3_class(cnd, "RPostgres_error")
  expect_s3_class(cnd, "RPostgres_error_42P01")
  expect_identical(cnd$sqlstate, "42P01")
})

test_that("syntax error carries SQLSTATE 42601", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  cnd <- tryCatch(
    dbGetQuery(con, "SELECT FROM WHERE"),
    error = function(e) e
  )
  expect_identical(cnd$sqlstate, "42601")
})

test_that("RAISE EXCEPTION USING ERRCODE is exposed", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  sql <- "DO $$ BEGIN RAISE EXCEPTION 'boom' USING ERRCODE = 'FS002', HINT = 'fix it'; END $$;"
  cnd <- tryCatch(dbExecute(con, sql), error = function(e) e)

  expect_s3_class(cnd, "RPostgres_error_FS002")
  expect_identical(cnd$sqlstate, "FS002")
  expect_identical(cnd$hint, "fix it")
  expect_match(conditionMessage(cnd), "boom")
})

test_that("classed condition can be caught by SQLSTATE handler", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  handled <- tryCatch(
    dbGetQuery(con, "SELECT * FROM no_such_table_579"),
    RPostgres_error_42P01 = function(e) "caught"
  )
  expect_identical(handled, "caught")
})

test_that("unique constraint violation exposes constraint and SQLSTATE", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  dbExecute(con, "CREATE TEMP TABLE t579 (id int PRIMARY KEY)")
  dbExecute(con, "INSERT INTO t579 VALUES (1)")
  cnd <- tryCatch(
    dbExecute(con, "INSERT INTO t579 VALUES (1)"),
    error = function(e) e
  )
  expect_identical(cnd$sqlstate, "23505")
  expect_false(is.null(cnd$constraint))
})

test_that("error message remains backward compatible", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  cnd <- tryCatch(
    dbGetQuery(con, "SELECT * FROM no_such_table_579"),
    error = function(e) e
  )
  # The server's part of the message depends on its `lc_messages` setting.
  expect_match(conditionMessage(cnd), "^Failed to prepare query : ")
})

test_that("server errors are rlang errors with the calling context", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  cnd <- tryCatch(
    dbGetQuery(con, "SELECT * FROM no_such_table_579"),
    error = function(e) e
  )
  expect_s3_class(cnd, "rlang_error")
  # The error is signalled from C++ (detached from the R call stack) and the
  # calling context is restored by rethrow().
  expect_false(is.null(conditionCall(cnd)))
})

test_that("COPY errors carry the SQLSTATE and the DBI call", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  dbExecute(con, "CREATE TEMP TABLE t579_copy (id int PRIMARY KEY)")
  dbAppendTable(con, "t579_copy", data.frame(id = 1L), copy = TRUE)

  # Error from the server once the data has been sent
  cnd <- tryCatch(
    dbAppendTable(con, "t579_copy", data.frame(id = 1L), copy = TRUE),
    error = function(e) e
  )
  expect_s3_class(cnd, "RPostgres_error_23505")
  expect_identical(cnd$constraint, "t579_copy_pkey")
  expect_identical(conditionCall(cnd)[[1L]], quote(dbAppendTable))

  # Error from the server when the COPY starts
  cnd <- tryCatch(
    dbAppendTable(
      con,
      "t579_copy",
      data.frame(no_such_column = 1L),
      copy = TRUE
    ),
    error = function(e) e
  )
  expect_s3_class(cnd, "RPostgres_error_42703")

  cnd <- tryCatch(
    dbWriteTable(con, "t579_copy", data.frame(id = 1L), append = TRUE),
    error = function(e) e
  )
  expect_s3_class(cnd, "RPostgres_error_23505")
  expect_identical(conditionCall(cnd)[[1L]], quote(dbWriteTable))
})

test_that("errors at bind and fetch time name dbBind() and dbFetch()", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  res <- dbSendQuery(con, "SELECT 1 / $1::int AS x")
  cnd <- tryCatch(dbBind(res, list(0L)), error = function(e) e)
  dbClearResult(res)
  expect_s3_class(cnd, "RPostgres_error_22012")
  expect_identical(conditionCall(cnd)[[1L]], quote(dbBind))

  res <- dbSendQuery(con, "SELECT 1 / (3 - generate_series(1, 5)) AS x")
  cnd <- tryCatch(dbFetch(res), error = function(e) e)
  dbClearResult(res)
  expect_s3_class(cnd, "RPostgres_error_22012")
  expect_identical(conditionCall(cnd)[[1L]], quote(dbFetch))
})

test_that("errors detected by libpq carry the class but no SQLSTATE", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))
  victim <- postgresDefault()
  on.exit(try(dbDisconnect(victim), silent = TRUE), add = TRUE)

  pid <- dbGetQuery(victim, "SELECT pg_backend_pid() AS pid")$pid
  dbGetQuery(con, "SELECT pg_terminate_backend($1)", params = list(pid))
  # pg_terminate_backend() only signals the backend; wait until it is gone.
  for (i in 1:50) {
    alive <- dbGetQuery(
      con,
      "SELECT count(*) AS n FROM pg_stat_activity WHERE pid = $1",
      params = list(pid)
    )$n
    if (alive == 0) {
      break
    }
    Sys.sleep(0.1)
  }

  cnd <- tryCatch(dbGetQuery(victim, "SELECT 1"), error = function(e) e)
  expect_s3_class(cnd, "RPostgres_error")
  expect_null(cnd$sqlstate)
  expect_identical(
    grep("^RPostgres_error_", class(cnd), value = TRUE),
    character()
  )
})

test_that("existing handlers for plain errors still catch server errors", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  expect_error(
    dbGetQuery(con, "SELECT * FROM no_such_table_579"),
    class = "error"
  )
  handled <- tryCatch(
    dbGetQuery(con, "SELECT * FROM no_such_table_579"),
    error = function(e) "caught"
  )
  expect_identical(handled, "caught")
  res <- try(dbGetQuery(con, "SELECT * FROM no_such_table_579"), silent = TRUE)
  expect_s3_class(res, "try-error")
})

test_that("diagnostic fields are filled in", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  # Server messages follow `lc_messages`, which only a privileged role may set.
  tryCatch(
    dbExecute(con, "SET lc_messages TO 'C'"),
    RPostgres_error = function(e) skip("Cannot set lc_messages")
  )

  dbExecute(
    con,
    "CREATE TEMP TABLE t579_fields (id int PRIMARY KEY, x int NOT NULL)"
  )
  dbExecute(con, "INSERT INTO t579_fields VALUES (1, 1)")
  schema <- dbGetQuery(
    con,
    "SELECT nspname FROM pg_namespace WHERE oid = pg_my_temp_schema()"
  )$nspname

  cnd <- tryCatch(
    dbExecute(con, "INSERT INTO t579_fields VALUES (1, 1)"),
    error = function(e) e
  )
  expect_identical(cnd$sqlstate, "23505")
  expect_identical(cnd$detail, "Key (id)=(1) already exists.")
  expect_identical(cnd$constraint, "t579_fields_pkey")
  expect_identical(cnd$table, "t579_fields")
  expect_identical(cnd$schema, schema)
  expect_null(cnd$hint)

  cnd <- tryCatch(
    dbExecute(con, "INSERT INTO t579_fields VALUES (2, NULL)"),
    error = function(e) e
  )
  expect_identical(cnd$sqlstate, "23502")
  expect_identical(cnd$column, "x")
  expect_identical(cnd$table, "t579_fields")

  cnd <- tryCatch(
    dbExecute(
      con,
      "DO $$ BEGIN RAISE EXCEPTION 'boom' USING ERRCODE = 'FS002', DETAIL = 'more', HINT = 'fix it'; END $$;"
    ),
    error = function(e) e
  )
  expect_identical(cnd$detail, "more")
  expect_identical(cnd$hint, "fix it")
  expect_match(cnd$context, "PL/pgSQL")

  cnd <- tryCatch(
    dbExecute(
      con,
      "DO $$ BEGIN RAISE EXCEPTION 'typed' USING DATATYPE = 'int4'; END $$;"
    ),
    error = function(e) e
  )
  expect_identical(cnd$datatype, "int4")
})

test_that("server errors are formatted nicely", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  # Server messages follow `lc_messages`, which only a privileged role may set.
  tryCatch(
    dbExecute(con, "SET lc_messages TO 'C'"),
    RPostgres_error = function(e) skip("Cannot set lc_messages")
  )

  # Drop the server-dependent CONTEXT / LINE / position lines so the snapshot is
  # stable across PostgreSQL versions.
  scrub <- function(x) {
    x <- x[!grepl("^(CONTEXT|LINE|DETAIL|\\s*\\^)", x)]
    x
  }

  expect_snapshot(
    error = TRUE,
    transform = scrub,
    dbGetQuery(con, "SELECT * FROM no_such_table_579")
  )

  expect_snapshot(
    error = TRUE,
    transform = scrub,
    dbExecute(
      con,
      "DO $$ BEGIN RAISE EXCEPTION 'boom' USING ERRCODE = 'FS002'; END $$;"
    )
  )

  dbExecute(con, "CREATE TEMP TABLE t579_snap (id int PRIMARY KEY)")
  dbAppendTable(con, "t579_snap", data.frame(id = 1L))
  expect_snapshot(
    error = TRUE,
    transform = scrub,
    dbAppendTable(con, "t579_snap", data.frame(id = 1L))
  )

  res <- dbSendQuery(con, "SELECT 1 / (3 - generate_series(1, 5)) AS x")
  expect_snapshot(error = TRUE, transform = scrub, dbFetch(res))
  dbClearResult(res)
})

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
  # No bullets: the message is the step followed by libpq's full text.
  expect_match(conditionMessage(cnd), "^Failed to [a-z ]+ : .+")
  expect_false(grepl("SQLSTATE", conditionMessage(cnd)))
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

  local_c_messages(con)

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

  cnd <- tryCatch(
    dbExecute(
      con,
      "DO $$ BEGIN EXECUTE 'SELECT * FROM no_such_table_579'; END $$"
    ),
    error = function(e) e
  )
  expect_identical(cnd$sqlstate, "42P01")
  expect_identical(cnd$internal_query, "SELECT * FROM no_such_table_579")
  expect_identical(cnd$internal_position, "15")
  expect_null(cnd$position)

  cnd <- tryCatch(
    dbGetQuery(con, "SELECT no_such_column FROM pg_class"),
    error = function(e) e
  )
  expect_identical(cnd$position, "8")
  expect_null(cnd$internal_query)
  expect_null(cnd$internal_position)
})

test_that("warnings queued by the failing call travel with the error", {
  warning_text <- "PQcancel() failed: could not connect"

  # A server error
  cnd <- tryCatch(
    signal_pq_error(
      "Failed to prepare query",
      "Failed to prepare query : ERROR:  boom",
      list(sqlstate = "42P01", primary = "boom"),
      warnings = warning_text
    ),
    error = function(e) e
  )
  expect_s3_class(cnd, "RPostgres_error_42P01")
  expect_identical(cnd$warnings, warning_text)
  expect_identical(
    conditionMessage(cnd),
    paste(
      "Failed to prepare query : boom",
      "i SQLSTATE: 42P01",
      paste0("i Warning: ", warning_text),
      sep = "\n"
    )
  )

  # An error detected by libpq keeps its text, the warnings follow
  cnd <- tryCatch(
    signal_pq_error(
      "Failed to send query",
      "Failed to send query : server closed the connection\n",
      warnings = c(paste0(warning_text, "\n"), "second\nline")
    ),
    error = function(e) e
  )
  expect_s3_class(cnd, "RPostgres_error")
  expect_identical(cnd$warnings, c(warning_text, "second\nline"))
  expect_identical(
    conditionMessage(cnd),
    paste(
      "Failed to send query : server closed the connection",
      paste0("i Warning: ", warning_text),
      "i Warning: second",
      "  line",
      sep = "\n"
    )
  )

  # No warnings, no field and no bullet
  cnd <- tryCatch(
    signal_pq_error(
      "step",
      "step : text",
      list(sqlstate = "XX000", primary = "x")
    ),
    error = function(e) e
  )
  expect_null(cnd$warnings)
  expect_false(grepl("Warning", conditionMessage(cnd)))
})

test_that("the statement excerpt points to the position", {
  excerpt <- function(statement, position) {
    out <- pq_statement_excerpt(statement, position)
    if (is.null(out)) {
      return(out)
    }
    strsplit(out, "\n", fixed = TRUE)[[1]]
  }

  expect_identical(
    excerpt("SELECT FROM WHERE", "13"),
    c("LINE 1: SELECT FROM WHERE", "                    ^")
  )
  # After the end of the input
  expect_identical(
    excerpt("SELECT 1 +", "11"),
    c("LINE 1: SELECT 1 +", "                  ^")
  )
  # "\r\n", "\r" and "\n" each end one line; a tab is shown as a space
  expect_identical(
    excerpt("SELECT 1;\r\nSELECT 2;\rSELECT\tx", "29"),
    c("LINE 3: SELECT x", "               ^")
  )
  # The position counts characters, the caret columns
  expect_identical(
    excerpt("SELECT '\u00e4\u4e2d', x", "14"),
    c("LINE 1: SELECT '\u00e4\u4e2d', x", paste0(strrep(" ", 22), "^"))
  )
  # A long line is cut at the end, at the start, or both
  long <- strrep("x", 100)
  expect_identical(
    excerpt(long, "1"),
    c(paste0("LINE 1: ", strrep("x", 60), "..."), "        ^")
  )
  expect_identical(
    excerpt(long, "100"),
    c(paste0("LINE 1: ...", strrep("x", 60)), paste0(strrep(" ", 70), "^"))
  )
  expect_identical(
    excerpt(long, "70"),
    c(
      paste0("LINE 1: ...", strrep("x", 60), "..."),
      paste0(strrep(" ", 61), "^")
    )
  )
  # A long statement is not split as a whole
  huge <- paste0("SELECT ", strrep("1+", 5e5), "x")
  expect_identical(
    excerpt(huge, as.character(nchar(huge))),
    c(
      paste0("LINE 1: ...+", strrep("1+", 29), "x"),
      paste0(strrep(" ", 70), "^")
    )
  )
  # No excerpt without a statement or for a position outside of it
  expect_null(excerpt(NULL, "1"))
  expect_null(excerpt("SELECT", NULL))
  expect_null(excerpt("SELECT", "0"))
  expect_null(excerpt("SELECT", "8"))
  expect_null(excerpt("SELECT", "abc"))
  # nor for a statement that is not valid UTF-8
  invalid <- "SELECT '\xff', x"
  Encoding(invalid) <- "UTF-8"
  expect_null(excerpt(invalid, "15"))
})

test_that("conditionMessage() is the primary text followed by the fields", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))
  local_c_messages(con)

  cnd <- tryCatch(
    dbExecute(
      con,
      "DO $$ BEGIN RAISE EXCEPTION 'boom' USING ERRCODE = 'FS002', DETAIL = 'more', HINT = 'fix it'; END $$;"
    ),
    error = function(e) e
  )
  expect_identical(
    conditionMessage(cnd),
    paste(
      "Failed to fetch row : boom",
      "i SQLSTATE: FS002",
      "i Detail: more",
      "i Hint: fix it",
      "i Context: PL/pgSQL function inline_code_block line 1 at RAISE",
      sep = "\n"
    )
  )
})

test_that("printed errors: objects the statement refers to", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))
  local_c_messages(con)

  # Undefined table: the server sets only the position, not the table
  expect_snapshot(
    error = TRUE,
    dbGetQuery(con, "SELECT * FROM no_such_table_579")
  )
  # Undefined column
  expect_snapshot(
    error = TRUE,
    dbGetQuery(con, "SELECT no_such_column FROM pg_class")
  )
  # Syntax error
  expect_snapshot(error = TRUE, dbGetQuery(con, "SELECT FROM WHERE"))
  # The excerpt shows the line of the statement that holds the position,
  # and braces are not interpolated
  expect_snapshot(
    error = TRUE,
    dbGetQuery(con, "SELECT 1,\r\n  '{x}', no_such_column\nFROM pg_class")
  )
  # A long line is cut around the position
  expect_snapshot(
    error = TRUE,
    dbGetQuery(
      con,
      paste(
        "SELECT",
        strrep("1, ", 30),
        "no_such_column,",
        strrep("2, ", 30),
        "3"
      )
    )
  )
})

test_that("printed errors: statements run by the server", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))
  local_c_messages(con)

  # Dynamic SQL in PL/pgSQL: the internal query and its position
  expect_snapshot(
    error = TRUE,
    dbExecute(
      con,
      "DO $$ BEGIN EXECUTE 'SELECT * FROM no_such_table_579'; END $$"
    )
  )
  expect_snapshot(
    error = TRUE,
    dbExecute(
      con,
      "DO $$ BEGIN EXECUTE 'SELECT *\n  FROM no_such_table_579'; END $$"
    )
  )
})

test_that("printed errors: constraint violations", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))
  local_c_messages(con)

  dbExecute(
    con,
    "CREATE TEMP TABLE t579_print (id int PRIMARY KEY, x int NOT NULL CHECK (x > 0))"
  )
  dbExecute(con, "INSERT INTO t579_print VALUES (1, 1)")

  # Unique violation: detail, schema, table, constraint
  expect_snapshot(
    error = TRUE,
    transform = scrub_temp_schema,
    dbExecute(con, "INSERT INTO t579_print VALUES (1, 1)")
  )
  # Not-null violation: column
  expect_snapshot(
    error = TRUE,
    transform = scrub_server_version,
    dbExecute(con, "INSERT INTO t579_print VALUES (2, NULL)")
  )
  # Check violation
  expect_snapshot(
    error = TRUE,
    transform = scrub_temp_schema,
    dbExecute(con, "INSERT INTO t579_print VALUES (3, -1)")
  )
  # The same through COPY
  expect_snapshot(
    error = TRUE,
    transform = scrub_temp_schema,
    dbAppendTable(con, "t579_print", data.frame(id = 1L, x = 1L))
  )
})

test_that("printed errors: data type", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))
  local_c_messages(con)

  # Invalid input for a type
  expect_snapshot(error = TRUE, dbGetQuery(con, "SELECT 'abc'::int"))

  # A domain constraint names the data type
  dbExecute(con, "CREATE DOMAIN pg_temp.posint_579 AS int CHECK (VALUE > 0)")
  expect_snapshot(
    error = TRUE,
    transform = scrub_temp_schema,
    dbGetQuery(con, "SELECT (-1)::pg_temp.posint_579")
  )
})

test_that("printed errors: raised by PL/pgSQL", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))
  local_c_messages(con)

  # Custom code with detail, hint and context
  expect_snapshot(
    error = TRUE,
    dbExecute(
      con,
      "DO $$ BEGIN RAISE EXCEPTION 'boom' USING ERRCODE = 'FS002', DETAIL = 'more', HINT = 'fix it'; END $$;"
    )
  )

  # Context over several lines from a function
  dbExecute(
    con,
    "CREATE FUNCTION pg_temp.f579() RETURNS int LANGUAGE plpgsql AS $$ BEGIN RETURN 1 / 0; END $$"
  )
  expect_snapshot(
    error = TRUE,
    transform = scrub_server_version,
    dbGetQuery(con, "SELECT pg_temp.f579()")
  )

  # At fetch time
  res <- dbSendQuery(con, "SELECT 1 / (3 - generate_series(1, 5)) AS x")
  expect_snapshot(error = TRUE, dbFetch(res))
  dbClearResult(res)
})

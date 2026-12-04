# These tests replace the connection with one that fails,
# so they need no server and connect to none.

test_that("a failed connection is tried once and its error kept", {
  local_default_cache()
  attempts <- local_failing_connect()

  expect_false(suppressMessages(postgresHasDefault()))
  expect_false(suppressMessages(postgresHasDefault()))
  expect_error(connect_default(), "connection refused")
  expect_length(attempts(), 1)
})

test_that("neutral arguments fail at once after a plain failure", {
  local_default_cache()
  attempts <- local_failing_connect()

  expect_error(connect_default(), "connection refused")
  expect_error(connect_default(bigint = "integer"), "connection refused")
  expect_error(connect_default(timezone = NULL), "connection refused")
  expect_length(attempts(), 1)

  expect_error(connect_default(dbname = "other"), "connection refused")
  expect_length(attempts(), 2)
})

test_that("a failing neutral call tries the plain connection once", {
  local_default_cache()
  attempts <- local_failing_connect()

  expect_error(connect_default(check_interrupts = TRUE), "connection refused")
  expect_equal(attempts(), list(list(check_interrupts = TRUE), list()))

  expect_error(connect_default(application_name = "x"), "connection refused")
  expect_error(connect_default(), "connection refused")
  expect_length(attempts(), 2)
})

test_that("a changed PG environment variable tries again", {
  local_default_cache()
  attempts <- local_failing_connect()

  expect_error(connect_default(), "connection refused")
  withr::local_envvar(PGHOST = "elsewhere.invalid")
  expect_error(connect_default(), "connection refused")
  expect_error(connect_default(), "connection refused")
  expect_length(attempts(), 2)
})

test_that("nothing is cached when RPOSTGRES_REQUIRE_SERVER is true", {
  local_default_cache()
  attempts <- local_failing_connect()
  withr::local_envvar(RPOSTGRES_REQUIRE_SERVER = "true")

  expect_error(connect_default(), "connection refused")
  expect_error(connect_default(), "connection refused")
  expect_length(attempts(), 2)
})

test_that("nothing is cached in an interactive session", {
  local_default_cache()
  attempts <- local_failing_connect()
  withr::local_options(rlang_interactive = TRUE)

  expect_error(connect_default(), "connection refused")
  expect_error(connect_default(), "connection refused")
  expect_length(attempts(), 2)
})

test_that("a failure keeps its time", {
  local_default_cache()
  local_failing_connect()

  expect_error(connect_default(), "connection refused")
  cache <- get("default_failures", envir = asNamespace("RPostgres"))
  expect_s3_class(cache$entries[[1]]$time, "POSIXct")
})

test_that("a failure expires after 60 seconds", {
  local_default_cache()
  attempts <- local_failing_connect()
  cache <- get("default_failures", envir = asNamespace("RPostgres"))

  expect_error(connect_default(), "connection refused")
  cache$entries[[1]]$time <- Sys.time() - 59
  expect_error(connect_default(), "connection refused")
  expect_length(attempts(), 1)

  cache$entries[[1]]$time <- Sys.time() - 61
  expect_error(connect_default(), "connection refused")
  expect_length(attempts(), 2)
  expect_length(cache$entries, 1)
})

test_that("an expired plain failure no longer stops neutral arguments", {
  local_default_cache()
  attempts <- local_failing_connect()
  cache <- get("default_failures", envir = asNamespace("RPostgres"))

  expect_error(connect_default(), "connection refused")
  cache$entries[[1]]$time <- Sys.time() - 61
  expect_error(connect_default(bigint = "integer"), "connection refused")
  expect_equal(attempts(), list(list(), list(bigint = "integer"), list()))
})

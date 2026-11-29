test_that("a host set in the environment or in the arguments is used alone", {
  withr::local_envvar(PGHOST = "/nonexistent", PGHOSTADDR = NA, PGSERVICE = NA)
  expect_identical(default_host_candidates(list()), list(NULL))

  withr::local_envvar(PGHOST = NA)
  expect_identical(default_host_candidates(list(host = "db")), list(NULL))
  expect_identical(default_host_candidates(list(service = "s")), list(NULL))
  expect_identical(default_host_candidates(list(hostaddr = "::1")), list(NULL))
})

test_that("without a host, socket directories and localhost are tried", {
  skip_on_os("windows")
  withr::local_envvar(PGHOST = NA, PGHOSTADDR = NA, PGSERVICE = NA)

  # No server listens on port 1, so no socket file exists for it
  expect_identical(
    default_host_candidates(list(port = 1)),
    list(NULL, "localhost")
  )
})

test_that("the socket file name uses the first port, 5432 by default", {
  withr::local_envvar(PGPORT = NA)
  expect_identical(default_port(), "5432")
  expect_identical(default_port(5433), "5433")
  expect_identical(default_port("5433, 5434"), "5433")

  withr::local_envvar(PGPORT = "")
  expect_identical(default_port(), "5432")
  withr::local_envvar(PGPORT = "6543,6544")
  expect_identical(default_port(), "6543")
})

test_that("connect_default() returns the first connection that works", {
  local_default_host()
  local_mocked_bindings(
    default_host_candidates = function(args) list(NULL, "/a", "localhost"),
    connect_host = function(host, args) {
      if (identical(host, "/a")) "con" else stop("Connection refused")
    }
  )
  expect_identical(connect_default(), "con")
  expect_identical(postgres_default_args(), list(host = "/a"))
})

test_that("connect_default() reports every failed attempt, first lines only", {
  local_mocked_bindings(
    default_host_candidates = function(args) list(NULL, "/a", "localhost"),
    connect_host = function(host, args) {
      stop("Connection refused\n\tIs the server running on that host?")
    }
  )
  expect_snapshot(connect_default(), error = TRUE)
})

test_that("a server that answers with an error ends the search", {
  tried <- list()
  local_mocked_bindings(
    default_host_candidates = function(args) list(NULL, "/a", "localhost"),
    connect_host = function(host, args) {
      tried <<- c(tried, list(host))
      stop("password authentication failed for user \"x\"")
    }
  )
  expect_error(connect_default(), "password authentication failed")
  expect_identical(tried, list(NULL))
})

test_that("the socket directory libpq has tried is not tried again", {
  tried <- list()
  local_mocked_bindings(
    default_host_candidates = function(args) list(NULL, "/a", "localhost"),
    connect_host = function(host, args) {
      tried <<- c(tried, list(host))
      stop(
        "connection to server on socket \"/a/.s.PGSQL.5432\" failed: ",
        "No such file or directory"
      )
    }
  )
  expect_error(connect_default())
  expect_identical(tried, list(NULL, "localhost"))
})

test_that("the fallback host reaches dbConnect() once, with a timeout", {
  local_default_host()
  calls <- list()
  local_mocked_bindings(
    default_host_candidates = function(args) list(NULL, "/a"),
    dbConnect = function(drv, ...) {
      calls[[length(calls) + 1]] <<- list(...)
      if (length(calls) == 1) stop("Connection refused") else "con"
    }
  )
  withr::local_envvar(PGCONNECT_TIMEOUT = NA)
  expect_identical(connect_default(host = NULL, dbname = "db"), "con")
  expect_identical(calls[[1]], list(host = NULL, dbname = "db"))
  expect_identical(
    calls[[2]],
    list(host = "/a", dbname = "db", connect_timeout = "5")
  )

  calls <- list()
  withr::local_envvar(PGCONNECT_TIMEOUT = "2")
  connect_default(dbname = "db")
  expect_identical(calls[[2]], list(dbname = "db", host = "/a"))
})

test_that("NULL arguments other than the host reach dbConnect()", {
  local_default_host()
  calls <- list()
  local_mocked_bindings(
    default_host_candidates = function(args) list(NULL),
    dbConnect = function(drv, ...) {
      calls[[length(calls) + 1]] <<- list(...)
      "con"
    }
  )
  connect_default(timezone = NULL, timezone_out = NULL)
  expect_identical(calls[[1]], list(timezone = NULL, timezone_out = NULL))
})

test_that("postgresDefault(timezone = NULL) keeps the server's time zone", {
  con <- postgresDefault(timezone = NULL)
  on.exit(dbDisconnect(con))
  # The database default, unaffected by any SET TIMEZONE
  server_tz <- dbGetQuery(
    con,
    "SELECT reset_val FROM pg_settings WHERE name = 'TimeZone'"
  )[[1]]
  expect_identical(con@timezone, server_tz)
})

test_that("postgresHasDefault() returns FALSE quickly without a server", {
  withr::local_envvar(
    PGHOST = tempfile(),
    PGHOSTADDR = NA,
    PGSERVICE = NA,
    PGCONNECT_TIMEOUT = "2"
  )
  time <- system.time(
    expect_message(
      expect_false(postgresHasDefault()),
      "Could not connect to the default PostgreSQL database"
    )
  )
  expect_lt(time[["elapsed"]], 5)
})

test_that("postgresHasDefault() falls back quickly without a server", {
  withr::local_envvar(
    PGHOST = NA,
    PGHOSTADDR = NA,
    PGSERVICE = NA,
    PGCONNECT_TIMEOUT = NA
  )
  local_default_host()
  # No server listens on port 1, so every attempt fails
  time <- system.time(
    expect_message(
      expect_false(postgresHasDefault(port = 1)),
      "Could not connect to the default PostgreSQL database"
    )
  )
  expect_lt(time[["elapsed"]], 10)
})

test_that("postgresDefault() skips without a server", {
  withr::local_envvar(PGHOST = tempfile(), PGHOSTADDR = NA, PGSERVICE = NA)
  expect_condition(postgresDefault(), class = "skip")
})

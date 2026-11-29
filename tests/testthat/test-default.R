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
  expect_identical(
    default_host_candidates(list(host = NULL, port = 1)),
    list(NULL, "localhost")
  )
})

test_that("connect_default() returns the first connection that works", {
  local_mocked_bindings(
    default_host_candidates = function(args) list(NULL, "/a", "localhost"),
    connect_host = function(host, ...) {
      if (identical(host, "/a")) "con" else stop("nope ", host)
    }
  )
  expect_identical(connect_default(), "con")
})

test_that("connect_default() reports every failed attempt", {
  local_mocked_bindings(
    default_host_candidates = function(args) list(NULL, "/a", "localhost"),
    connect_host = function(host, ...) stop("nope")
  )
  expect_snapshot(connect_default(), error = TRUE)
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

test_that("postgresDefault() skips without a server", {
  withr::local_envvar(PGHOST = tempfile(), PGHOSTADDR = NA, PGSERVICE = NA)
  expect_condition(postgresDefault(), class = "skip")
})

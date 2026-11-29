test_that("dbClearResult() from a warning handler during dbFetch() works (#668)", {
  conn <- postgresDefault()
  on.exit(dbDisconnect(conn), add = TRUE)

  for (immediate in c(FALSE, TRUE)) {
    rs <- dbSendQuery(conn, "SET TIME ZONE 'UTC'", immediate = immediate)
    messages <- character()
    res <- withCallingHandlers(
      dbFetch(rs),
      warning = function(w) {
        # Only our warning, unrelated ones are not under test
        if (!grepl("dbFetch()", conditionMessage(w), fixed = TRUE)) {
          return()
        }
        messages <<- c(messages, conditionMessage(w))
        dbClearResult(rs)
        invokeRestart("muffleWarning")
      }
    )

    expect_equal(
      messages,
      "Don't need to call dbFetch() for statements, only for queries"
    )
    expect_equal(nrow(res), 0L)
    expect_false(dbIsValid(rs))
    expect_true(dbIsValid(conn))
    expect_equal(dbGetQuery(conn, "SELECT 1 AS a")$a, 1L)
  }
})

test_that("dbFetch() still warns for statements (#668)", {
  conn <- postgresDefault()
  on.exit(dbDisconnect(conn), add = TRUE)

  for (immediate in c(FALSE, TRUE)) {
    rs <- dbSendQuery(conn, "SET TIME ZONE 'UTC'", immediate = immediate)
    expect_warning(
      res <- dbFetch(rs),
      "Don't need to call dbFetch() for statements",
      fixed = TRUE
    )
    expect_equal(nrow(res), 0L)
    expect_true(dbIsValid(rs))
    dbClearResult(rs)
  }
})

test_that("a warning turned into an error leaves the result usable (#668)", {
  conn <- postgresDefault()
  on.exit(dbDisconnect(conn), add = TRUE)

  for (immediate in c(FALSE, TRUE)) {
    rs <- dbSendQuery(conn, "SET TIME ZONE 'UTC'", immediate = immediate)
    withr::with_options(
      list(warn = 2),
      expect_error(dbFetch(rs), "Don't need to call dbFetch()", fixed = TRUE)
    )
    expect_true(dbIsValid(rs))
    dbClearResult(rs)
    expect_false(dbIsValid(rs))
    expect_equal(dbGetQuery(conn, "SELECT 1 AS a")$a, 1L)
  }
})

test_that("dbClearResult() from a handler for cancelling the previous query works (#668)", {
  conn <- postgresDefault()
  on.exit(dbDisconnect(conn), add = TRUE)

  rs1 <- dbSendQuery(conn, "SELECT generate_series(1, 3) AS a")
  messages <- character()
  rs2 <- withCallingHandlers(
    dbSendQuery(conn, "SELECT 2 AS a"),
    warning = function(w) {
      if (!grepl("cancelling previous query", conditionMessage(w))) {
        return()
      }
      messages <<- c(messages, conditionMessage(w))
      dbClearResult(rs1)
      invokeRestart("muffleWarning")
    }
  )
  on.exit(dbClearResult(rs2), add = TRUE, after = FALSE)

  expect_equal(
    messages,
    "Closing open result set, cancelling previous query"
  )
  expect_false(dbIsValid(rs1))
  expect_equal(dbFetch(rs2)$a, 2L)
})

test_that("dbDisconnect() from a handler for cancelling the previous query fails cleanly (#668)", {
  conn <- postgresDefault()

  rs1 <- dbSendQuery(conn, "SELECT generate_series(1, 3) AS a")
  # Used to crash R
  expect_error(
    withCallingHandlers(
      dbSendQuery(conn, "SELECT 2 AS a"),
      warning = function(w) {
        suppressWarnings(dbDisconnect(conn))
        invokeRestart("muffleWarning")
      }
    ),
    "Invalid connection"
  )
  expect_false(dbIsValid(conn))
})

test_that("cancelling the previous query still warns", {
  conn <- postgresDefault()
  on.exit(dbDisconnect(conn), add = TRUE)

  rs1 <- dbSendQuery(conn, "SELECT generate_series(1, 3) AS a")
  expect_warning(
    rs2 <- dbSendQuery(conn, "SELECT 2 AS a"),
    "Closing open result set, cancelling previous query",
    fixed = TRUE
  )
  on.exit(dbClearResult(rs2), add = TRUE, after = FALSE)
  expect_false(dbIsValid(rs1))
  expect_equal(dbFetch(rs2)$a, 2L)
})

# Not a regression test: this warning was already signaled before any C++ work.
# It guards the order of the checks in result_create().
test_that("a warning turned into an error keeps the previous result (#668)", {
  conn <- postgresDefault()
  on.exit(dbDisconnect(conn), add = TRUE)

  rs1 <- dbSendQuery(conn, "SELECT generate_series(1, 3) AS a")
  withr::with_options(
    list(warn = 2),
    expect_error(
      dbSendQuery(conn, "SELECT 2 AS a"),
      "cancelling previous query",
      fixed = TRUE
    )
  )
  expect_true(dbIsValid(rs1))
  expect_equal(dbFetch(rs1)$a, 1:3)
  dbClearResult(rs1)
})

test_that("dbDisconnect() with an open result still warns", {
  conn <- postgresDefault()

  rs <- dbSendQuery(conn, "SELECT 1 AS a")
  expect_warning(
    dbDisconnect(conn),
    "There is a result object still in use.",
    fixed = TRUE
  )
  expect_false(dbIsValid(conn))
})

test_that("dbClearResult() from a handler for the warning in dbDisconnect() works (#668)", {
  conn <- postgresDefault()

  rs <- dbSendQuery(conn, "SELECT generate_series(1, 3) AS a")
  messages <- character()
  withCallingHandlers(
    dbDisconnect(conn),
    warning = function(w) {
      messages <<- c(messages, conditionMessage(w))
      dbClearResult(rs)
      invokeRestart("muffleWarning")
    }
  )
  expect_match(messages, "There is a result object still in use.", fixed = TRUE)
  expect_false(dbIsValid(conn))
  expect_false(dbIsValid(rs))
})

test_that("dbDisconnect() from a handler for the warning in dbDisconnect() works (#668)", {
  conn <- postgresDefault()

  rs <- dbSendQuery(conn, "SELECT generate_series(1, 3) AS a")
  messages <- character()
  withCallingHandlers(
    dbDisconnect(conn),
    warning = function(w) {
      messages <<- c(messages, conditionMessage(w))
      # Already released when the warning is signaled
      expect_warning(dbDisconnect(conn), "Already disconnected")
      invokeRestart("muffleWarning")
    }
  )
  expect_match(
    messages,
    "There is a result object still in use.",
    fixed = TRUE
  )
  expect_false(dbIsValid(conn))
})

# A sanity check: PQcancel() does not fail here, so nothing is queued either way
test_that("a garbage-collected result leaves no warning for later calls (#668)", {
  conn <- postgresDefault()
  on.exit(dbDisconnect(conn), add = TRUE)

  local({
    rs <- dbSendQuery(conn, "SELECT generate_series(1, 3) AS a")
    NULL
  })
  invisible(gc())
  expect_no_warning(res <- dbGetQuery(conn, "SELECT 1 AS a"))
  expect_equal(res$a, 1L)
})

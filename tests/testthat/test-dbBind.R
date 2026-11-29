test_that("dbBind() rejects named parameters with an actionable error", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  res <- dbSendQuery(con, "SELECT $1::int AS a")
  on.exit(dbClearResult(res), add = TRUE, after = FALSE)

  expect_error(
    dbBind(res, list(a = 1L)),
    "must not be named.*by position.*unname"
  )

  dbBind(res, unname(data.frame(a = 1:2)))
  expect_equal(dbFetch(res), data.frame(a = 1:2))
})

test_that("dbBindArrow() rejects streams with named columns (#642)", {
  skip_if_not_installed("nanoarrow")

  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  res <- dbSendQueryArrow(con, "SELECT $1::int AS a")
  on.exit(dbClearResult(res), add = TRUE, after = FALSE)

  stream <- nanoarrow::as_nanoarrow_array_stream(data.frame(a = 1:2))
  expect_error(
    dbBindArrow(res, stream),
    "must not be named.*by position.*as_nanoarrow_array_stream"
  )
})

test_that("dbBindArrow() binds unnamed columns to $1, $2 by position", {
  skip_if_not_installed("nanoarrow")

  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  res <- dbSendQueryArrow(con, "SELECT $1::int AS a, $2::text AS b")
  on.exit(dbClearResult(res), add = TRUE, after = FALSE)

  # unname() leaves the columns of the stream with empty names
  data <- unname(data.frame(x = 1:2, y = c("u", "v")))
  dbBindArrow(res, nanoarrow::as_nanoarrow_array_stream(data))
  expect_equal(
    as.data.frame(dbFetchArrow(res)),
    data.frame(a = 1:2, b = c("u", "v"))
  )
})

test_that("a stream passed to dbBind() gets its own error", {
  skip_if_not_installed("nanoarrow")

  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  res <- dbSendQuery(con, "SELECT $1::int AS a")
  on.exit(dbClearResult(res), add = TRUE, after = FALSE)

  data <- unname(data.frame(a = 1:2))
  stream <- nanoarrow::as_nanoarrow_array_stream(data)
  expect_error(
    dbBind(res, stream),
    "must not be a nanoarrow stream in `dbBind\\(\\)`.*dbBindArrow"
  )
})

test_that("dbGetQueryArrow() accepts a stream as `params` (#661)", {
  skip_if_not_installed("nanoarrow")

  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  stream <- nanoarrow::as_nanoarrow_array_stream(unname(data.frame(a = 1L)))
  expect_equal(
    as.data.frame(dbGetQueryArrow(con, "SELECT $1::int AS a", params = stream)),
    data.frame(a = 1L)
  )

  # One execution per row, as with dbBindArrow()
  data <- unname(data.frame(x = 1:3, y = c("u", "v", "w")))
  stream <- nanoarrow::as_nanoarrow_array_stream(data)
  expect_equal(
    as.data.frame(dbGetQueryArrow(
      con,
      "SELECT $1::int AS a, $2::text AS b",
      params = stream
    )),
    data.frame(a = 1:3, b = c("u", "v", "w"))
  )
})

test_that("dbSendQueryArrow() accepts a stream as `params` (#661)", {
  skip_if_not_installed("nanoarrow")

  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  data <- unname(data.frame(x = 1:2))
  stream <- nanoarrow::as_nanoarrow_array_stream(data)
  res <- dbSendQueryArrow(con, "SELECT $1::int AS a", params = stream)
  on.exit(dbClearResult(res), add = TRUE, after = FALSE)

  expect_equal(as.data.frame(dbFetchArrow(res)), data.frame(a = 1:2))
})

test_that("a failing bind in `params` leaves no open result set (#661)", {
  skip_if_not_installed("nanoarrow")

  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  # Named columns are rejected, for a stream and for a list
  stream <- nanoarrow::as_nanoarrow_array_stream(data.frame(a = 1L))
  expect_error(
    dbGetQueryArrow(con, "SELECT $1::int AS a", params = stream),
    "must not be named"
  )
  expect_no_warning(dbGetQuery(con, "SELECT 1 AS a"))

  expect_error(
    dbGetQuery(con, "SELECT $1::int AS a", params = list(a = 1L)),
    "must not be named"
  )
  expect_no_warning(dbGetQuery(con, "SELECT 1 AS a"))
})

test_that("a list as `params` works as before", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  expect_equal(
    dbGetQuery(con, "SELECT $1::int AS a", params = list(1:2)),
    data.frame(a = 1:2)
  )

  skip_if_not_installed("nanoarrow")
  expect_equal(
    as.data.frame(dbGetQueryArrow(
      con,
      "SELECT $1::int AS a",
      params = list(1L)
    )),
    data.frame(a = 1L)
  )
})

test_that("an error in `params` leaves no open result set", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  expect_error(
    dbGetQuery(con, "SELECT $1::int AS a", params = stop("boom")),
    "boom"
  )
  expect_no_warning(dbGetQuery(con, "SELECT 1 AS a"))
})

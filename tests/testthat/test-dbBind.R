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

test_that("a stream passed as `params` gets its own error", {
  skip_if_not_installed("nanoarrow")

  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  # dbGetQueryArrow(params = stream) passes the stream on to dbBind() unchanged
  res <- dbSendQuery(con, "SELECT $1::int AS a")
  on.exit(dbClearResult(res), add = TRUE, after = FALSE)

  data <- unname(data.frame(a = 1:2))
  stream <- nanoarrow::as_nanoarrow_array_stream(data)
  expect_error(
    dbBind(res, stream),
    "must not be a nanoarrow stream.*dbBindArrow.*dbSendQueryArrow"
  )
})

test_that("infinite dates and timestamps with time zone are returned as Inf (#655)", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  res <- dbGetQuery(
    con,
    "SELECT 'infinity'::date AS a, '-infinity'::date AS b,
      'infinity'::timestamptz AS c, '-infinity'::timestamptz AS d"
  )
  expect_identical(unclass(res$a), Inf)
  expect_identical(unclass(res$b), -Inf)
  expect_identical(as.numeric(res$c), Inf)
  expect_identical(as.numeric(res$d), -Inf)
})

test_that("infinite timestamps do not depend on the rest of the query (#655)", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  alone <- dbGetQuery(con, "SELECT 'infinity'::timestamp AS c")$c
  with_others <- dbGetQuery(
    con,
    "SELECT 1 AS x, 'infinity'::timestamp AS c, 'abc' AS y"
  )$c
  padded <- dbGetQuery(
    con,
    "SELECT repeat('x', 1000) AS a, 'infinity'::timestamp AS c"
  )$c
  expect_false(is.finite(alone))
  expect_identical(with_others, alone)
  expect_identical(padded, alone)
})

test_that("dates outside years 1 to 9999 are parsed (#655)", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  dates <- c(
    "10000-01-01",
    "5874897-12-31",
    "0044-03-15 BC",
    "0001-01-01 BC",
    "4713-11-24 BC",
    "0001-01-01",
    "2020-02-29"
  )
  sql <- paste0(
    "SELECT d, d - '1970-01-01'::date AS days FROM (VALUES ",
    paste0("('", dates, "'::date)", collapse = ", "),
    ") AS t(d)"
  )
  res <- dbGetQuery(con, sql)
  expect_s3_class(res$d, "Date")
  expect_equal(unclass(res$d), as.numeric(res$days))
  # 1 BC is year 0
  expect_equal(res$d[[4]], as.Date(ISOdate(0, 1, 1)))
})

test_that("timestamps outside years 1 to 9999 are parsed (#655)", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  timestamps <- c(
    "10000-01-01 12:00:00",
    "294276-12-31 23:59:59",
    "0044-03-15 12:00:00.25 BC",
    "4713-11-24 00:00:00 BC",
    "2020-01-01 12:00:00.123456"
  )
  values <- paste0("('", timestamps, "')", collapse = ", ")
  sql <- paste0(
    "SELECT s::timestamp AS ts, s::timestamptz AS tstz,
      extract(epoch FROM s::timestamp)::float8 AS epoch
    FROM (VALUES ",
    values,
    ") AS t(s)"
  )
  res <- dbGetQuery(con, sql)
  expect_equal(as.numeric(res$ts), res$epoch)
  expect_equal(as.numeric(res$tstz), res$epoch)
  expect_equal(as.numeric(res$tstz[[3]]) %% 1, 0.25)
})

test_that("offsets from UTC with seconds are honored (#655)", {
  con <- postgresDefault(timezone = "Asia/Kolkata")
  on.exit(dbDisconnect(con))

  # Local mean time before 1854: PostgreSQL returns an offset of +05:53:28
  res <- dbGetQuery(
    con,
    "SELECT s::timestamptz AS tstz, s::timestamptz::text AS text,
      extract(epoch FROM s::timestamptz)::float8 AS epoch
    FROM (VALUES ('1850-01-01 00:00:00'), ('0044-03-15 00:00:00 BC'),
      ('2020-06-01 12:00:00.5')) AS t(s)"
  )
  expect_match(res$text[[1]], "[+]05:53:28$")
  expect_match(res$text[[2]], "[+]05:53:28 BC$")
  expect_match(res$text[[3]], "[+]05:30$")
  expect_equal(as.numeric(res$tstz), res$epoch)
})

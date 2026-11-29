test_that("money is read as a number with lc_monetary = 'C' (#654)", {
  con <- postgres_with_lc_monetary("C")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(con, c("1", "1234.56", "-1234.5", "0", "0.01", "-0.01")),
    c(1, 1234.56, -1234.5, 0, 0.01, -0.01)
  )
  expect_identical(
    dbGetQuery(con, "SELECT NULL::money AS m, 1::money AS n"),
    data.frame(m = NA_real_, n = 1)
  )
})

test_that("large money values are read with double precision (#654)", {
  con <- postgres_with_lc_monetary("C")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(
      con,
      c("92233720368547758.07", "-92233720368547758.08", "1234567890123.45")
    ),
    c(92233720368547758.07, -92233720368547758.08, 1234567890123.45)
  )
})

test_that("money is read as a number with lc_monetary = 'en_US.UTF-8' (#654)", {
  # $1,234,567.89, -$1,234.50
  con <- postgres_with_lc_monetary("en_US.UTF-8")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(con, c("1234567.891", "-1234.5", "0", "0.01", "123")),
    c(1234567.89, -1234.5, 0, 0.01, 123)
  )
})

test_that("money is read as a number with lc_monetary = 'de_DE.UTF-8' (#654)", {
  # 1.234.567,89 €, -1.234,50 €
  con <- postgres_with_lc_monetary("de_DE.UTF-8")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(con, c("1234567.891", "-1234.5", "0", "0.01", "123")),
    c(1234567.89, -1234.5, 0, 0.01, 123)
  )
})

test_that("money is read as a number with lc_monetary = 'de_CH.UTF-8' (#654)", {
  # CHF 1’234’567.89, CHF- 1’234.50
  con <- postgres_with_lc_monetary("de_CH.UTF-8")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(con, c("1234567.891", "-1234.5", "0", "0.01", "123")),
    c(1234567.89, -1234.5, 0, 0.01, 123)
  )
})

test_that("money is read as a number with lc_monetary = 'fr_FR.UTF-8' (#654)", {
  # 1 234 567,89 € with narrow no-break spaces
  con <- postgres_with_lc_monetary("fr_FR.UTF-8")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(con, c("1234567.891", "-1234.5", "0", "0.01", "123")),
    c(1234567.89, -1234.5, 0, 0.01, 123)
  )
})

test_that("money is read as a number with lc_monetary = 'sv_SE.UTF-8' (#654)", {
  # 1 234 567,89 kr, -1 234,50 kr
  con <- postgres_with_lc_monetary("sv_SE.UTF-8")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(con, c("1234567.891", "-1234.5", "0", "0.01", "123")),
    c(1234567.89, -1234.5, 0, 0.01, 123)
  )
})

test_that("money is read as a number with lc_monetary = 'nl_NL.UTF-8' (#654)", {
  # € 1.234.567,89, € -1.234,50
  con <- postgres_with_lc_monetary("nl_NL.UTF-8")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(con, c("1234567.891", "-1234.5", "0", "0.01", "123")),
    c(1234567.89, -1234.5, 0, 0.01, 123)
  )
})

test_that("money is read as a number with lc_monetary = 'pt_BR.UTF-8' (#654)", {
  # R$ 1.234.567,89, -R$ 1.234,50
  con <- postgres_with_lc_monetary("pt_BR.UTF-8")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(con, c("1234567.891", "-1234.5", "0", "0.01", "123")),
    c(1234567.89, -1234.5, 0, 0.01, 123)
  )
})

test_that("money without fractional digits is NA if ambiguous (#654)", {
  # ¥1,234,568, ¥-1,235, ¥123: "1,235" could also mean 1.235.
  con <- postgres_with_lc_monetary("ja_JP.UTF-8")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(con, c("1234567.891", "123", "-5", "0")),
    c(1234568, 123, -5, 0)
  )
  expect_warning(
    expect_identical(read_money(con, "-1234.5"), NA_real_),
    "unambiguously"
  )
})

test_that("money with three fractional digits is NA if ambiguous (#654)", {
  # د.ك. 1,234,567.891, د.ك. 1,234.500-, د.ك. 0.010: "1.500" could mean 1500.
  con <- postgres_with_lc_monetary("ar_KW.UTF-8")
  on.exit(dbDisconnect(con))

  expect_equal(
    read_money(con, c("1234567.891", "-1234.5", "0.01", "0")),
    c(1234567.891, -1234.5, 0.01, 0)
  )
  expect_warning(
    expect_identical(read_money(con, "1.5"), NA_real_),
    "unambiguously"
  )
})

test_that("numeric and float values are unaffected (#654)", {
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  expect_identical(
    dbGetQuery(
      con,
      paste(
        "SELECT 1234.5::numeric AS a, -1e300::float8 AS b,",
        "'Infinity'::float8 AS c, 1.5::float4 AS d"
      )
    ),
    data.frame(a = 1234.5, b = -1e300, c = Inf, d = 1.5)
  )
})

test_that("unparseable money values warn once per column and fetch (#654)", {
  con <- postgres_with_lc_monetary("ja_JP.UTF-8")
  on.exit(dbDisconnect(con))

  sql <- paste(
    "SELECT (1000 + i)::money AS m, 1::money AS n, (1000 * i)::money AS o",
    "FROM generate_series(1, 2000) AS i ORDER BY i"
  )
  res <- dbSendQuery(con, sql)
  on.exit(dbClearResult(res), add = TRUE, after = FALSE)

  warnings <- character()
  df <- withCallingHandlers(
    dbFetch(res, n = 1500),
    warning = function(w) {
      warnings <<- c(warnings, conditionMessage(w))
      invokeRestart("muffleWarning")
    }
  )
  expect_length(warnings, 2)
  expect_match(
    warnings[[1]],
    "Column `m`: can't parse 1500 value",
    fixed = TRUE
  )
  expect_match(warnings[[1]], "1,001", fixed = TRUE)
  # 1000 * i is ambiguous only up to 999,999.
  expect_match(warnings[[2]], "Column `o`: can't parse 999 value", fixed = TRUE)
  expect_true(all(is.na(df$m)))
  expect_identical(df$n, rep(1, 1500))
  expect_identical(df$o[1000:1500], 1000 * (1000:1500))

  # The count starts afresh with the next fetch.
  expect_warning(df <- dbFetch(res), "can't parse 500 value", fixed = TRUE)
  expect_identical(nrow(df), 500L)
})

test_that("the warning for unparseable values is not a format string (#654)", {
  con <- postgres_with_lc_monetary("ja_JP.UTF-8")
  on.exit(dbDisconnect(con))

  expect_warning(
    df <- dbGetQuery(con, 'SELECT 1234::money AS "a%s%n%d"'),
    "Column `a%s%n%d`: can't parse 1 value(s)",
    fixed = TRUE
  )
  expect_identical(df[[1]], NA_real_)
})

test_that("peeking at the first row does not warn (#654)", {
  con <- postgres_with_lc_monetary("ja_JP.UTF-8")
  on.exit(dbDisconnect(con))

  res <- dbSendQuery(
    con,
    "SELECT (1000 + i)::money AS m FROM generate_series(1, 3) AS i"
  )
  on.exit(dbClearResult(res), add = TRUE, after = FALSE)

  expect_no_warning(df <- dbFetch(res, n = 0))
  expect_identical(nrow(df), 0L)
  expect_no_warning(dbColumnInfo(res))

  warnings <- character()
  df <- withCallingHandlers(
    dbFetch(res),
    warning = function(w) {
      warnings <<- c(warnings, conditionMessage(w))
      invokeRestart("muffleWarning")
    }
  )
  expect_length(warnings, 1)
  expect_match(warnings, "can't parse 3 value(s)", fixed = TRUE)
  expect_identical(nrow(df), 3L)
})

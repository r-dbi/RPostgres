# Differential check: text vs binary result transport (prototype).
#
# For each binary-eligible type, query edge values once in text and once in
# binary mode (RPOSTGRES_RESULT_FORMAT) and list every value that differs.
#
# Usage (needs the prototype build of RPostgres and the usual PG* variables):
#   Rscript bench/binary-transport-diff.R

library(DBI)
library(RPostgres)

options(warn = 1)

con <- dbConnect(Postgres())

fetch_mode <- function(sql, mode) {
  if (mode == "binary") {
    Sys.setenv(RPOSTGRES_RESULT_FORMAT = "binary")
  } else {
    Sys.unsetenv("RPOSTGRES_RESULT_FORMAT")
  }
  on.exit(Sys.unsetenv("RPOSTGRES_RESULT_FORMAT"))
  tryCatch(dbGetQuery(con, sql)$v, error = function(e) e)
}

# Sanity check: binary mode must actually be in effect
stopifnot(
  !identical(
    fetch_mode("SELECT 0.1::float4 AS v", "text"),
    fetch_mode("SELECT 0.1::float4 AS v", "binary")
  )
)

server_version <- dbGetQuery(con, "SHOW server_version_num")[[1]]

cases <- list(
  bool = c("true", "false", "NULL"),
  int2 = c("-32768", "32767", "0", "NULL"),
  int4 = c("-2147483648", "-2147483647", "2147483647", "0", "NULL"),
  oid = c("0", "2147483647", "2147483648", "2147483649", "4294967295", "NULL"),
  int8 = c("'-9223372036854775808'", "9223372036854775807", "0", "-1", "NULL"),
  float8 = c(
    "0",
    "'-0'",
    "0.1",
    "1.0/3",
    "pi()",
    "1e308",
    "'1.7976931348623157e308'",
    "'5e-324'",
    "'2.2250738585072014e-308'",
    "'NaN'",
    "'Infinity'",
    "'-Infinity'",
    "NULL"
  ),
  float4 = c(
    "0",
    "'-0'",
    "0.1",
    "0.3",
    "1.5",
    "'1e-45'",
    "'1.17549435e-38'",
    "'3.4028235e38'",
    "16777217",
    "'NaN'",
    "'Infinity'",
    "'-Infinity'",
    "NULL"
  ),
  numeric = c(
    "0",
    "123.45",
    "123.4500",
    "-0.001",
    "0.1",
    "1.0/3",
    "'0.00000000000000000001'",
    "'12345678901234567890.12345678901234567890'",
    "'3.14159265358979323846264338327950288419716939937510'",
    "'9007199254740993'",
    "'1e300'",
    "'1e-300'",
    "'1e400'",
    "'-1e400'",
    "'1e-400'",
    "'0.1000000000000000055511151231257827021181583404541015625'",
    "'1234567890.12'::numeric(12,2)",
    "'-1234567890.12'::numeric(12,2)",
    if (server_version >= 150000) {
      c("12345::numeric(5,-2)", "'123456789'::numeric(9,-5)")
    },
    "'NaN'",
    if (server_version >= 140000) c("'Infinity'", "'-Infinity'"),
    "NULL"
  ),
  text = c(
    "''",
    "'abc'",
    "'äöü 日本語 🎉'",
    "E'tab\\there'",
    "repeat('x', 10000)",
    "NULL"
  ),
  varchar = c("'abc'::varchar(3)", "''", "NULL"),
  bpchar = c("'ab'::char(5)", "'äö'::char(3)", "NULL"),
  name = c("'abc'", "repeat('n', 63)", "NULL"),
  `"char"` = c(
    "'A'",
    "''",
    "' '",
    "'\\001'",
    "'\\177'",
    "'\\200'",
    "'\\377'",
    "'\\\\'",
    "NULL"
  ),
  json = c(
    "'{\"a\": [1, 2.50, \"x\"]}'",
    "'\"ü\"'",
    "'null'",
    "'  [1,2]  '",
    "NULL"
  ),
  jsonb = c(
    "'{\"a\": [1, 2.50, \"x\"]}'",
    "'\"ü\"'",
    "'null'",
    "'  [1,2]  '",
    "NULL"
  ),
  bytea = c(
    "'\\x'",
    "'\\x00'",
    "'\\x00ff80'",
    "'abc'",
    "(SELECT string_agg(set_byte('\\x00'::bytea, 0, i), ''::bytea) FROM generate_series(0, 255) i)",
    "NULL"
  ),
  uuid = c(
    "'00000000-0000-0000-0000-000000000000'",
    "'ffffffff-ffff-ffff-ffff-ffffffffffff'",
    "'A0EEBC99-9C0B-4EF8-BB6D-6BB9BD380A11'",
    "NULL"
  ),
  date = c(
    "'2000-01-01'",
    "'1970-01-01'",
    "'1969-12-31'",
    "'1900-02-28'",
    "'0001-01-01'",
    "'0001-12-31 BC'",
    "'4713-01-01 BC'",
    "'9999-12-31'",
    "'10000-01-01'",
    "'5874897-12-31'",
    "'infinity'",
    "'-infinity'",
    "NULL"
  ),
  time = c(
    "'00:00:00'",
    "'12:34:56.5'",
    "'12:34:56.123456'",
    "'23:59:59.999999'",
    "'24:00:00'",
    "NULL"
  ),
  timetz = c(
    "'12:34:56.789+05:30'",
    "'00:00:00-12'",
    "'23:59:59.999999+14'",
    "'24:00:00+00'",
    "NULL"
  ),
  timestamp = c(
    "'2000-01-01 00:00:00'",
    "'2026-11-29 12:34:56.123456'",
    "'1969-12-31 23:59:59.999999'",
    "'1970-01-01 00:00:00.000001'",
    "'1900-01-01 12:00:00.5'",
    "'0001-01-01 00:00:00'",
    "'0001-12-31 23:59:59 BC'",
    "'4713-01-01 00:00:00 BC'",
    "'9999-12-31 23:59:59.999999'",
    "'10000-01-01 00:00:00'",
    "'294276-12-31 23:59:59.999999'",
    "'infinity'",
    "'-infinity'",
    "NULL"
  ),
  timestamptz = c(
    "'2000-01-01 00:00:00+00'",
    "'2026-11-29 12:34:56.123456+00'",
    "'2026-07-01 12:34:56.123456+00'",
    "'1969-12-31 23:59:59.999999+00'",
    "'1900-01-01 12:00:00.5+00'",
    "'1850-06-01 00:00:00+00'",
    "'0001-01-01 00:00:00+00'",
    "'0001-12-31 23:59:59+00 BC'",
    "'9999-12-31 23:59:59.999999+00'",
    "'10000-01-01 00:00:00+00'",
    "'294276-12-31 23:59:59.999999+00'",
    "'infinity'",
    "'-infinity'",
    "NULL"
  ),
  void = c("pg_sleep(0)")
)

timezones <- c(
  "UTC",
  "America/New_York",
  "Asia/Kolkata",
  "America/St_Johns",
  "Europe/Amsterdam"
)

fmt <- function(x) {
  if (inherits(x, "error")) {
    return(paste("ERROR:", conditionMessage(x)))
  }
  if (is.list(x)) {
    return(vapply(
      x,
      function(r) if (is.null(r)) "NULL" else paste(r, collapse = " "),
      ""
    ))
  }
  if (inherits(x, "integer64")) {
    return(as.character(x))
  }
  if (inherits(x, "POSIXct")) {
    return(paste0(
      format(x, "%Y-%m-%d %H:%M:%OS6 %Z"),
      " [",
      sprintf("%.17g", unclass(x)),
      "]"
    ))
  }
  if (is.double(x)) {
    return(sprintf("%.17g", unclass(x)))
  }
  encodeString(as.character(x), quote = '"')
}

value_sql <- function(type, value) {
  if (type == "void" || grepl("::", value, fixed = TRUE)) {
    return(value)
  }
  paste0("(", value, ")::", type)
}

diffs <- list()

check_type <- function(type, values, tz) {
  for (value in values) {
    sql <- paste0("SELECT ", value_sql(type, value), " AS v")
    text <- fetch_mode(sql, "text")
    binary <- fetch_mode(sql, "binary")
    if (!identical(text, binary)) {
      diffs[[length(diffs) + 1]] <<- data.frame(
        type = type,
        timezone = tz,
        input = value,
        text = fmt(text),
        binary = fmt(binary),
        all_equal = paste(
          isTRUE(all.equal(text, binary)),
          if (!isTRUE(all.equal(text, binary))) {
            paste(all.equal(text, binary), collapse = "; ")
          } else {
            ""
          }
        )
      )
    }
  }
}

for (type in names(cases)) {
  if (type == "timestamptz") {
    next
  }
  check_type(type, cases[[type]], "UTC")
}

for (tz in timezones) {
  invisible(dbExecute(con, paste0("SET timezone = ", dbQuoteString(con, tz))))
  check_type("timestamptz", cases$timestamptz, tz)
}
invisible(dbExecute(con, "SET timezone = 'UTC'"))

# Whole-column check on many random values for float8, numeric, timestamptz
random_checks <- c(
  float8 = "SELECT (random() * 10 ^ (random() * 40 - 20))::float8 AS v FROM generate_series(1, 100000)",
  float4 = "SELECT (random() * 10 ^ (random() * 20 - 10))::float4 AS v FROM generate_series(1, 100000)",
  numeric = "SELECT round((random() * 10 ^ (random() * 30 - 10))::numeric, (random() * 20)::int) AS v FROM generate_series(1, 100000)",
  timestamptz = "SELECT to_timestamp(random() * 4e9 - 2e9) AS v FROM generate_series(1, 100000)"
)

invisible(dbExecute(con, "SELECT setseed(0.42)"))
random_summary <- list()
for (tz in c("UTC", "Asia/Kolkata", "America/St_Johns")) {
  invisible(dbExecute(con, paste0("SET timezone = ", dbQuoteString(con, tz))))
  for (nm in names(random_checks)) {
    if (tz != "UTC" && nm != "timestamptz") {
      next
    }
    invisible(dbExecute(con, "DROP TABLE IF EXISTS pg_temp.rnd"))
    invisible(dbExecute(
      con,
      paste0("CREATE TEMP TABLE rnd AS ", random_checks[[nm]])
    ))
    text <- fetch_mode("SELECT v FROM rnd", "text")
    binary <- fetch_mode("SELECT v FROM rnd", "binary")
    n_diff <- sum(text != binary | is.na(text) != is.na(binary), na.rm = TRUE)
    abs_diff <- abs(unclass(text) - unclass(binary))
    random_summary[[length(random_summary) + 1]] <- data.frame(
      type = nm,
      timezone = tz,
      n = length(text),
      n_diff = n_diff,
      n_diff_abs_gt_1e_3 = sum(abs_diff > 1e-3, na.rm = TRUE),
      max_abs_diff = max(abs_diff, na.rm = TRUE),
      max_rel_diff = max(
        abs_diff / pmax(abs(unclass(text)), 1e-300),
        na.rm = TRUE
      )
    )
  }
}
invisible(dbExecute(con, "SET timezone = 'UTC'"))

# Numeric: strtod() on an exact decimal string vs direct double accumulation
invisible(dbExecute(con, "DROP TABLE IF EXISTS pg_temp.rnd"))
invisible(dbExecute(
  con,
  paste0("CREATE TEMP TABLE rnd AS ", random_checks[["numeric"]])
))
via_strtod <- fetch_mode("SELECT v FROM rnd", "binary")
Sys.setenv(RPOSTGRES_NUMERIC_DECODE = "direct")
via_direct <- fetch_mode("SELECT v FROM rnd", "binary")
direct_12_2 <- {
  invisible(dbExecute(con, "DROP TABLE IF EXISTS pg_temp.rnd2"))
  invisible(dbExecute(
    con,
    "CREATE TEMP TABLE rnd2 AS SELECT round((random() * 1e10)::numeric, 2)::numeric(12,2) AS v FROM generate_series(1, 100000)"
  ))
  d <- fetch_mode("SELECT v FROM rnd2", "binary")
  Sys.unsetenv("RPOSTGRES_NUMERIC_DECODE")
  s <- fetch_mode("SELECT v FROM rnd2", "binary")
  t <- fetch_mode("SELECT v FROM rnd2", "text")
  c(n_diff_direct_vs_strtod = sum(d != s), n_diff_strtod_vs_text = sum(s != t))
}
Sys.unsetenv("RPOSTGRES_NUMERIC_DECODE")
numeric_direct <- c(
  n = length(via_strtod),
  n_diff_direct_vs_strtod = sum(via_strtod != via_direct),
  max_rel_diff = max(
    abs(via_strtod - via_direct) / pmax(abs(via_strtod), 1e-300)
  )
)

options(width = 250)
cat(
  "PostgreSQL ",
  dbGetQuery(con, "SHOW server_version")[[1]],
  "\n\n",
  sep = ""
)
cat("== Edge value differences (text vs binary)\n")
diff_df <- do.call(rbind, diffs)
print(diff_df, right = FALSE, row.names = FALSE)
cat("\n== Random sample differences\n")
print(do.call(rbind, random_summary), row.names = FALSE)
cat(
  "\n== numeric: direct double accumulation vs strtod() (random numeric, 1e5 values)\n"
)
print(numeric_direct)
cat("\n== numeric(12,2): direct vs strtod(), strtod() vs text (1e5 values)\n")
print(direct_12_2)

dbDisconnect(con)

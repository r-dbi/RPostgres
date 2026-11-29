# Benchmark: text vs binary result transport (prototype).
#
# Times dbGetQuery() over TCP to localhost in both modes in the same R session,
# toggling the RPOSTGRES_RESULT_FORMAT environment variable.
# Tables are filled once with generate_series(); each query reads the first
# n rows with LIMIT.
#
# Usage (needs the prototype build of RPostgres and the usual PG* variables):
#   Rscript bench/binary-transport-bench.R [output.csv]

library(DBI)
library(RPostgres)

args <- commandArgs(trailingOnly = TRUE)
out_file <- if (length(args) >= 1) args[[1]] else "bench/results.csv"

sizes <- c(1e3, 1e4, 1e5, 1e6)
max_n <- max(sizes)

con <- dbConnect(Postgres(), host = "localhost")
# LIMIT without ORDER BY must return the same rows every time:
# synchronized scans would start large sequential scans mid-table
invisible(dbExecute(con, "SET synchronize_seqscans = off"))

# name = list(columns = SQL expressions over i, send = binary send functions)
workloads <- list(
  int4 = list(c(v = "i::int4"), c(v = "int4send")),
  int8 = list(c(v = "i::int8 * 1000003"), c(v = "int8send")),
  float8 = list(c(v = "random()"), c(v = "float8send")),
  numeric = list(
    c(v = "round((random() * 1e9)::numeric, 2)::numeric(12,2)"),
    c(v = "numeric_send")
  ),
  timestamptz = list(
    c(v = "'2000-01-01'::timestamptz + random() * interval '30 years'"),
    c(v = "timestamptz_send")
  ),
  date = list(
    c(v = "'2000-01-01'::date + (random() * 10000)::int"),
    c(v = "date_send")
  ),
  text_short = list(c(v = "substr(md5(i::text), 1, 10)"), c(v = "textsend")),
  text_long = list(
    c(v = "substr(repeat(md5(i::text), 7), 1, 200)"),
    c(v = "textsend")
  ),
  bytea = list(
    c(v = "substring(decode(repeat(md5(i::text), 7), 'hex') from 1 for 100)"),
    c(v = "byteasend")
  ),
  uuid = list(c(v = "md5(i::text)::uuid"), c(v = "uuid_send")),
  bool = list(c(v = "i % 2 = 0"), c(v = "boolsend")),
  wide = list(
    c(
      i1 = "i::int4",
      i2 = "(i * 7)::int4",
      i3 = "(i % 1000)::int4",
      i4 = "(-i)::int4",
      b1 = "i::int8 * 1000003",
      b2 = "(i::int8 << 20)",
      d1 = "random()",
      d2 = "random() * 1e6",
      d3 = "i::float8 / 7",
      d4 = "-random()",
      n1 = "round((random() * 1e9)::numeric, 2)::numeric(12,2)",
      n2 = "round((random() * 1e3)::numeric, 2)::numeric(12,2)",
      t1 = "'2000-01-01'::timestamptz + random() * interval '30 years'",
      t2 = "'2020-01-01'::timestamptz + i * interval '1 second'",
      dt = "'2000-01-01'::date + (random() * 10000)::int",
      s1 = "substr(md5(i::text), 1, 10)",
      s2 = "substr(md5((i + 1)::text), 1, 20)",
      s3 = "'row ' || i",
      l1 = "i % 2 = 0",
      l2 = "i % 3 = 0"
    ),
    c(
      i1 = "int4send",
      i2 = "int4send",
      i3 = "int4send",
      i4 = "int4send",
      b1 = "int8send",
      b2 = "int8send",
      d1 = "float8send",
      d2 = "float8send",
      d3 = "float8send",
      d4 = "float8send",
      n1 = "numeric_send",
      n2 = "numeric_send",
      t1 = "timestamptz_send",
      t2 = "timestamptz_send",
      dt = "date_send",
      s1 = "textsend",
      s2 = "textsend",
      s3 = "textsend",
      l1 = "boolsend",
      l2 = "boolsend"
    )
  )
)

# Pre-fill tables ----------------------------------------------------------------

invisible(dbExecute(con, "SELECT setseed(0.1)"))
for (name in names(workloads)) {
  cols <- workloads[[name]][[1]]
  table <- paste0("bench_", name)
  invisible(dbExecute(con, paste0("DROP TABLE IF EXISTS ", table)))
  invisible(dbExecute(
    con,
    paste0(
      "CREATE TABLE ",
      table,
      " AS SELECT ",
      paste0(cols, " AS ", names(cols), collapse = ", "),
      " FROM generate_series(1, ",
      format(max_n, scientific = FALSE),
      ") AS i"
    )
  ))
  invisible(dbExecute(con, paste0("VACUUM ANALYZE ", table)))
}

# Payload bytes per row ------------------------------------------------------------
# Sum of the field payloads in each format, computed server-side
# (text output via ::text, binary via the type's send function).
# Excludes per-field length words and per-row message headers,
# which are the same in both formats.

payload_bytes <- function(name) {
  cols <- workloads[[name]][[1]]
  send <- workloads[[name]][[2]]
  table <- paste0("bench_", name)
  text_expr <- paste0(
    "coalesce(octet_length(",
    names(cols),
    "::text), 0)",
    collapse = " + "
  )
  bin_expr <- paste0(
    "coalesce(octet_length(",
    send,
    "(",
    names(cols),
    ")), 0)",
    collapse = " + "
  )
  res <- dbGetQuery(
    con,
    paste0(
      "SELECT avg(",
      text_expr,
      ")::float8 AS text, avg(",
      bin_expr,
      ")::float8 AS binary FROM ",
      table
    )
  )
  res
}

# Timing ----------------------------------------------------------------------------

# "binary_direct" also switches numeric decoding from strtod() on a decimal
# string to direct double accumulation (not bit-identical to text)
set_mode <- function(mode) {
  if (mode %in% c("binary", "binary_direct")) {
    Sys.setenv(RPOSTGRES_RESULT_FORMAT = "binary")
  } else {
    Sys.unsetenv("RPOSTGRES_RESULT_FORMAT")
  }
  if (mode == "binary_direct") {
    Sys.setenv(RPOSTGRES_NUMERIC_DECODE = "direct")
  } else {
    Sys.unsetenv("RPOSTGRES_NUMERIC_DECODE")
  }
}

results <- list()

for (name in names(workloads)) {
  bytes <- payload_bytes(name)
  for (n in sizes) {
    sql <- paste0(
      "SELECT * FROM bench_",
      name,
      " LIMIT ",
      format(n, scientific = FALSE)
    )

    modes <- c("text", "binary", if (name == "numeric") "binary_direct")

    res <- lapply(modes, function(mode) {
      set_mode(mode)
      dbGetQuery(con, sql)
    })
    set_mode("text")
    same <- vapply(res, identical, logical(1), res[[1]])
    rm(res)

    iterations <- if (n >= 1e6) {
      5
    } else if (n >= 1e5) {
      10
    } else {
      NULL
    }
    message(name, " n=", n)
    exprs <- lapply(modes, function(mode) {
      bquote({
        set_mode(.(mode))
        dbGetQuery(con, sql)
      })
    })
    names(exprs) <- modes
    bm <- bench::mark(
      exprs = exprs,
      check = FALSE,
      filter_gc = FALSE,
      min_time = 1,
      iterations = iterations,
      memory = TRUE
    )
    set_mode("text")

    results[[length(results) + 1]] <- data.frame(
      workload = name,
      n = n,
      mode = modes,
      median_s = as.numeric(bm$median),
      min_s = as.numeric(bm$min),
      itr_per_sec = bm$`itr/sec`,
      mem_alloc_bytes = as.numeric(bm$mem_alloc),
      n_itr = bm$n_itr,
      identical_to_text = same,
      payload_bytes_per_row = ifelse(modes == "text", bytes$text, bytes$binary)
    )
  }
}

results <- do.call(rbind, results)
write.csv(results, out_file, row.names = FALSE)

# Summary: binary / text ratio of the median time
wide <- reshape(
  results[c("workload", "n", "mode", "median_s")],
  idvar = c("workload", "n"),
  timevar = "mode",
  direction = "wide"
)
wide$ratio <- wide$median_s.binary / wide$median_s.text
wide$ratio_direct <- wide$median_s.binary_direct / wide$median_s.text
print(wide, row.names = FALSE, digits = 3)

for (name in names(workloads)) {
  invisible(dbExecute(con, paste0("DROP TABLE IF EXISTS bench_", name)))
}

dbDisconnect(con)

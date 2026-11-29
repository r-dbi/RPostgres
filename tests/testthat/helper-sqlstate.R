# Server messages follow `lc_messages`, which only a privileged role may set.
# Sets it to C for the connection, or skips the test.
local_c_messages <- function(con) {
  tryCatch(
    dbExecute(con, "SET lc_messages TO 'C'"),
    RPostgres_error = function(e) testthat::skip("Cannot set lc_messages")
  )
  invisible(con)
}

# The schema of temporary tables is numbered per backend.
scrub_temp_schema <- function(x) {
  gsub("pg_temp_[0-9]+", "pg_temp_N", x)
}

# Server text that differs between PostgreSQL versions,
# so that the snapshots show the bullets rather than the wording:
# the not-null message names the relation from PostgreSQL 13,
# and an expression in PL/pgSQL is an "SQL expression" from PostgreSQL 14.
scrub_server_version <- function(x) {
  x <- scrub_temp_schema(x)
  x <- gsub(' of relation "[^"]+"', "", x)
  gsub('SQL (statement|expression) "(SELECT )?', 'SQL expression "', x)
}

if (rlang::is_installed("DBItest")) {
  DBItest::make_context(
    Postgres(),
    # The host postgresDefault() found, if it needed a fallback
    postgres_default_args(),
    name = "RPostgres",

    # Redshift:
    # Redshift(),
    # list(
    #   host = Sys.getenv("TMP_DB_REDSHIFT_HOST"),
    #   port = as.integer(Sys.getenv("TMP_DB_REDSHIFT_PORT")),
    #   user = Sys.getenv("TMP_DB_REDSHIFT_USER"),
    #   password = Sys.getenv("TMP_DB_REDSHIFT_PASSWORD")
    # ),
    # name = "Redshift",

    tweaks = DBItest::tweaks(
      # Redshift:
      # omit_blob_tests = TRUE,

      dbitest_version = "1.9.0",

      # immediate = TRUE:
      placeholder_pattern = "$1",
      # Redshift:
      # placeholder_pattern = character(),
      date_cast = function(x) paste0("date '", x, "'"),
      time_cast = function(x) paste0("time '", x, "'"),
      timestamp_cast = function(x) paste0("timestamp '", x, "'"),
      is_null_check = function(x) paste0("(", x, "::text IS NULL)"),
      blob_cast = function(x) paste0("(", x, "::bytea)")
    ),
    default_skip = c(
      # Not implemented correctly for i386
      if (.Platform$r_arch == "i386") "append_roundtrip_timestamp",
      if (.Platform$r_arch == "i386") "append_roundtrip_timestamp_extended",
      if (.Platform$r_arch == "i386") "roundtrip_timestamp",
      if (.Platform$r_arch == "i386") "roundtrip_timestamp_extended",

      if (getRversion() < "3.6") "compliance",

      # Newly enabled by dbitest_version 1.9.0:
      # dbFetch(n = NA) errors instead of returning a chunk of rows
      "fetch_na_rows",
      # nanoarrow warns about lossy conversion of extended timestamps
      "arrow_write_table_arrow_roundtrip_timestamp_extended",
      "arrow_append_table_arrow_roundtrip_timestamp_extended",

      NULL
    )
  )
}

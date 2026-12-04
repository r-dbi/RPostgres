# Check if default database is available.

RPostgres examples and tests connect to a default database via
`dbConnect(`[`Postgres()`](https://rpostgres.r-dbi.org/dev/reference/Postgres.md)`)`.
This function checks if that database is available, and if not, displays
an informative message.

`postgresDefault()` works similarly but returns a connection on success
and throws a testthat skip condition on failure, making it suitable for
use in tests.

## Usage

``` r
postgresHasDefault(...)

postgresDefault(...)
```

## Arguments

- ...:

  Additional arguments passed on to
  [`dbConnect()`](https://dbi.r-dbi.org/reference/dbConnect.html)

## Value

`postgresHasDefault()` returns `TRUE` if a connection to the default
database succeeds, and `FALSE` otherwise. `postgresDefault()` returns a
connection object of class
[PqConnection](https://rpostgres.r-dbi.org/dev/reference/PqConnection-class.md),
and signals a testthat skip condition if the connection fails.

## Details

Outside an interactive session, as in `R CMD check`, tests and knitr, a
failed connection is remembered for 60 seconds, and later calls within
that time with the same arguments and the same `PG*` environment
variables fail at once with the same error instead of trying to connect
again. Once a call without arguments has failed, so do calls whose
arguments cannot make the connection succeed: `bigint`,
`check_interrupts`, `timezone`, `timezone_out` and `application_name`.
Without a server, each attempt can take seconds on some platforms, and
tests, examples and vignettes call these functions many times. A
successful connection is never remembered, and nothing is remembered
when the environment variable `RPOSTGRES_REQUIRE_SERVER` is `"true"`. To
try again at once after starting a server, call
[`dbConnect()`](https://dbi.r-dbi.org/reference/dbConnect.html)
directly.

## Examples

``` r
if (postgresHasDefault()) {
  db <- postgresDefault()
  print(dbListTables(db))
  dbDisconnect(db)
} else {
  message("No database connection.")
}
#> character(0)
```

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

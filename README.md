
<!-- README.md and index.md are generated from README.Rmd.
     Edit that file and render it the usual way: rmarkdown::render(), devtools::build_readme(), or the Knit button.
     The cynkratemplate package must be installed; it supplies the output format. -->

# RPostgres

<!-- badges: start -->

[![rcc](https://github.com/r-dbi/RPostgres/workflows/rcc/badge.svg)](https://github.com/r-dbi/RPostgres/actions)
[![Codecov test coverage](https://codecov.io/gh/r-dbi/RPostgres/graph/badge.svg)](https://app.codecov.io/gh/r-dbi/RPostgres/tree/main)
[![CRAN status](https://www.r-pkg.org/badges/version/RPostgres)](https://CRAN.R-project.org/package=RPostgres)
<!-- badges: end -->

RPostgres is an DBI-compliant interface to the postgres database.
It's a ground-up rewrite using C++ and [cpp11](https://github.com/r-lib/cpp11).
Compared to RPostgreSQL, it:

- Has full support for parameterised queries via `dbSendQuery()`, and `dbBind()`.

- Automatically cleans up open connections and result sets, ensuring that you don't need to worry about leaking connections or memory.

- Is a little faster, saving ~5 ms per query.
  (For reference, it takes around 5ms to retrieve a 1000 x 25 result set from a local database,
  so this is decent speed up for smaller queries.)

- A simplified build process that relies on system libpq.

## Goals and non-goals

RPostgres aims to:

- implement the [DBI specification](https://dbi.r-dbi.org/articles/spec.html) for PostgreSQL,
  and to keep proving it by running the `DBItest` suite as part of its own tests
- support parameterised queries through `dbSendQuery()` and `dbBind()`,
  so that values never have to be pasted into the SQL string
- map PostgreSQL types to the R types that fit them best:
  64-bit integers as [`bit64::integer64`](https://bit64.r-lib.org/reference/bit64-package.html) by default, `bytea` via `blob`, and date-time columns with an explicit time zone
- reach the PostgreSQL features that DBI has no generic for,
  such as `LISTEN`/`NOTIFY` through [`postgresWaitForNotify()`](https://rpostgres.r-dbi.org/reference/postgresWaitForNotify.html)
  and large objects through [`postgresImportLargeObject()`](https://rpostgres.r-dbi.org/reference/postgresImportLargeObject.html)
- serve AWS Redshift clusters through [`Redshift()`](https://rpostgres.r-dbi.org/reference/Redshift.html),
  with the behavior of individual methods adjusted where that cluster differs

It is explicitly not trying to:

- define what the database interface looks like:
  the generics, their semantics and the specification belong to DBI;
  this package supplies the PostgreSQL implementation
- translate R code into SQL: queries are handed to `dbSendQuery()` and friends as SQL strings
- bundle a client library: no `libpq` source ships with the package;
  the build links the one the platform provides and downloads a prebuilt binary where that one is missing or unsuitable
- reproduce the full driver/connection/result generality the original DBI design imagined:
  a driver has no real state and a PostgreSQL connection can only have one result set,
  so the driver class is an empty class used only for method dispatch,
  and a new query on a connection cancels any result set still open on it
- offer the whole specification on Redshift, where BLOBs are not supported

## Installation

``` r
# Install the latest RPostgres release from CRAN:
install.packages("RPostgres")

# Or the development version from GitHub:
# install.packages("pak")
pak::pak("r-dbi/RPostgres")
```

Discussions associated with DBI and related database packages take place on [R-SIG-DB](https://stat.ethz.ch/mailman/listinfo/r-sig-db).
The website [Databases using R](https://db.rstudio.com/) describes the tools and best practices in this ecosystem.

## Basic usage

``` r
library(DBI)
# Connect to the default postgres database
con <- dbConnect(RPostgres::Postgres())

dbListTables(con)
dbWriteTable(con, "mtcars", mtcars)
dbListTables(con)

dbListFields(con, "mtcars")
dbReadTable(con, "mtcars")

# You can fetch all results:
res <- dbSendQuery(con, "SELECT * FROM mtcars WHERE cyl = 4")
dbFetch(res)
dbClearResult(res)

# Or a chunk at a time
res <- dbSendQuery(con, "SELECT * FROM mtcars WHERE cyl = 4")
while(!dbHasCompleted(res)){
  chunk <- dbFetch(res, n = 5)
  print(nrow(chunk))
}
# Clear the result
dbClearResult(res)

# Disconnect from the database
dbDisconnect(con)
```

## Connecting to a specific Postgres instance

``` r
library(DBI)
# Connect to a specific postgres database i.e. Heroku
con <- dbConnect(RPostgres::Postgres(),dbname = 'DATABASE_NAME', 
                 host = 'HOST', # i.e. 'ec2-54-83-201-96.compute-1.amazonaws.com'
                 port = 5432, # or any other port specified by your DBA
                 user = 'USERNAME',
                 password = 'PASSWORD')
```

## Design notes

The original DBI design imagined that each package could instantiate X drivers,
with each driver having Y connections and each connection having Z results.
This turns out to be too general: a driver has no real state, for PostgreSQL each connection can only have one result set.
In the RPostgres package there's only one class on the C side: a connection, which optionally contains a result set.
On the R side, the driver class is just a dummy class with no contents (used only for dispatch),
and both the connection and result objects point to the same external pointer.

------------------------------------------------------------------------

Please note that the 'RPostgres' project is released with a [Contributor Code of Conduct](https://rpostgres.r-dbi.org/CODE_OF_CONDUCT.html).
By contributing to this project, you agree to abide by its terms.

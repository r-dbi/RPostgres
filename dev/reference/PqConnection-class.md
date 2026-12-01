# PqConnection and methods.

PqConnection and methods.

## Usage

``` r
# S3 method for class 'PqConnection'
format(x, ...)

# S4 method for class 'PqConnection'
dbGetInfo(dbObj, ...)

# S4 method for class 'PqConnection'
dbIsValid(dbObj, ...)

# S4 method for class 'PqConnection'
show(object)
```

## Value

[`format()`](https://rdrr.io/r/base/format.html) returns a string that
describes the connection.
[`dbGetInfo()`](https://dbi.r-dbi.org/reference/dbGetInfo.html) returns
a named list with the connection's database name, host, port, user name,
protocol, server version and backend process ID.
[`dbIsValid()`](https://dbi.r-dbi.org/reference/dbIsValid.html) returns
a scalar logical. [`show()`](https://rdrr.io/r/methods/show.html) prints
the connection and returns `NULL`, invisibly.

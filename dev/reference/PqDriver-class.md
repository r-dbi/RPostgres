# PqDriver and methods.

PqDriver and methods.

## Usage

``` r
# S4 method for class 'PqDriver'
dbGetInfo(dbObj, ...)

# S4 method for class 'PqDriver'
dbUnloadDriver(drv, ...)
```

## Value

[`dbGetInfo()`](https://dbi.r-dbi.org/reference/dbGetInfo.html) returns
a named list with the versions of the driver and of the libpq client
library.
[`dbUnloadDriver()`](https://dbi.r-dbi.org/reference/dbDriver.html)
returns `NULL`.

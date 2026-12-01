# PostgreSQL results.

PostgreSQL results.

## Usage

``` r
# S4 method for class 'PqResult'
dbColumnInfo(res, ...)

# S4 method for class 'PqResult'
dbGetRowCount(res, ...)

# S4 method for class 'PqResult'
dbGetRowsAffected(res, ...)

# S4 method for class 'PqResult'
dbGetStatement(res, ...)

# S4 method for class 'PqDriver'
dbIsValid(dbObj, ...)

# S4 method for class 'PqResult'
dbIsValid(dbObj, ...)
```

## Value

[`dbColumnInfo()`](https://dbi.r-dbi.org/reference/dbColumnInfo.html)
returns a data frame with one row per column of the result, with the
column's `name` and `type` among its columns.
[`dbGetRowCount()`](https://dbi.r-dbi.org/reference/dbGetRowCount.html)
and
[`dbGetRowsAffected()`](https://dbi.r-dbi.org/reference/dbGetRowsAffected.html)
return a scalar number.
[`dbGetStatement()`](https://dbi.r-dbi.org/reference/dbGetStatement.html)
returns the SQL query as a string.
[`dbIsValid()`](https://dbi.r-dbi.org/reference/dbIsValid.html) returns
a scalar logical.

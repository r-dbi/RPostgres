#' Postgres driver
#'
#' @export
#' @useDynLib RPostgres, .registration = TRUE
#' @import methods DBI
Postgres <- function() {
  new("PqDriver")
}

#' PqDriver and methods.
#'
#' @return `dbGetInfo()` returns a named list with the versions of the driver and of the libpq client library.
#'   `dbUnloadDriver()` returns `NULL`.
#'
#' @export
#' @keywords internal
setClass("PqDriver", contains = "DBIDriver")

# Set during installation time for the correct library
PACKAGE_VERSION <- utils::packageVersion(utils::packageName())

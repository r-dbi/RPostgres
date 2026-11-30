#' Redshift driver/connection
#'
#' Use `drv = Redshift()` instead of `drv = Postgres()` to connect to an AWS Redshift cluster.
#' All methods in \pkg{RPostgres} and downstream packages can be called on such connections.
#' Some have different behavior for Redshift connections, to ensure better interoperability.
#'
#' @return `Redshift()` returns a driver object of class `RedshiftDriver`.
#'   `dbConnect()` returns a connection object of class `RedshiftConnection`,
#'   which inherits from [PqConnection-class].
#' @inheritParams Postgres
#' @export
Redshift <- function() {
  new("RedshiftDriver")
}

#' @export
#' @rdname Redshift
setClass("RedshiftDriver", contains = "PqDriver")

#' @export
#' @rdname Redshift
setClass("RedshiftConnection", contains = "PqConnection")

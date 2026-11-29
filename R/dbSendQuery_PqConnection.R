#' @param immediate If `TRUE`, uses the `PGsendQuery()` API instead of `PGprepare()`.
#'   This allows to pass multiple statements and turns off the ability to pass parameters.
#'
#' @section Multiple queries and statements:
#' With `immediate = TRUE`, it is possible to pass multiple queries or statements, separated by semicolons.
#' For multiple statements, the resulting value of [dbGetRowsAffected()] corresponds to the total number of affected rows.
#' If multiple queries are used, all queries must return data with the same column names and types.
#' Queries and statements can be mixed.
#' @rdname postgres-query
#' @usage NULL
dbSendQuery_PqConnection <- function(
  conn,
  statement,
  params = NULL,
  ...,
  immediate = FALSE
) {
  stopifnot(is.character(statement))

  statement <- enc2utf8(statement)
  # Evaluate `params` before creating the result,
  # so that an error there leaves no open result set behind
  force(params)

  rs <- new(
    "PqResult",
    conn = conn,
    ptr = rethrow(result_create(conn@ptr, statement, immediate)),
    sql = statement,
    bigint = conn@bigint
  )

  if (!is.null(params)) {
    # Do not leave an open result set behind if binding fails
    on.exit(dbClearResult(rs))
    # dbSendQueryArrow() and dbGetQueryArrow() pass a stream here unchanged
    if (inherits(params, "nanoarrow_array_stream")) {
      dbBindArrow(rs, params)
    } else {
      dbBind(rs, params)
    }
    on.exit(NULL)
  }

  rs
}

#' @rdname postgres-query
#' @export
setMethod("dbSendQuery", "PqConnection", dbSendQuery_PqConnection)

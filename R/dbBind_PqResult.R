#' @rdname postgres-query
#' @usage NULL
dbBind_PqResult <- function(res, params, ...) {
  # A stream passed to dbBind() directly is not converted,
  # and its names are those of its methods.
  # dbSendQuery() binds a stream in `params` with dbBindArrow() instead.
  if (inherits(params, "nanoarrow_array_stream")) {
    stopc(
      "`params` must not be a nanoarrow stream in `dbBind()`: ",
      "bind a stream with `dbBindArrow()` instead."
    )
  }
  if (!is.null(names(params))) {
    stopc(
      "`params` must not be named: ",
      "RPostgres matches parameters to $1, $2, ... by position. ",
      "Remove the names with `unname()`. ",
      "For `dbBindArrow()`, call `unname()` on the data frame ",
      "before `nanoarrow::as_nanoarrow_array_stream()`."
    )
  }
  if (!is.list(params)) {
    params <- as.list(params)
  }

  params <- factor_to_string(params, warn = TRUE)
  params <- fix_posixt(params, res@conn@timezone)
  params <- difftime_to_hms(params)
  params <- fix_numeric(params)
  params <- prepare_for_binding(params)
  rethrow(result_bind(res@ptr, params))
  invisible(res)
}

#' @rdname postgres-query
#' @export
setMethod("dbBind", "PqResult", dbBind_PqResult)

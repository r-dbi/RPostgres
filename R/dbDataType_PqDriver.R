#' Determine database type for R vector.
#'
#' @param dbObj Postgres driver or connection.
#' @param obj Object to convert
#' @return A character vector of SQL data types,
#'   named by column if `obj` is a data frame.
#' @keywords internal
#' @rdname dbDataType
#' @usage NULL
dbDataType_PqDriver <- function(dbObj, obj, ...) {
  if (is.data.frame(obj)) {
    return(vapply(obj, dbDataType, "", dbObj = dbObj))
  }
  get_data_type(obj)
}

#' @rdname dbDataType
#' @export
setMethod("dbDataType", "PqDriver", dbDataType_PqDriver)

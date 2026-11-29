#' RPostgres error conditions
#'
#' @description
#' When the server reports an error,
#' RPostgres raises an [rlang::abort()] condition
#' that carries PostgreSQL's `SQLSTATE` code
#' and the other diagnostic fields reported by libpq.
#' The class vector of the condition is
#' `c("RPostgres_error_<SQLSTATE>", "RPostgres_error", "rlang_error", "error", "condition")`,
#' so handlers can dispatch on a specific code or on all RPostgres errors.
#' Branch on the code rather than on the message,
#' which the server may translate according to its `lc_messages` setting.
#'
#' @details
#' An error raised while a statement runs names the DBI method that ran it,
#' such as [DBI::dbSendQuery()], [DBI::dbFetch()], [DBI::dbBind()] or [DBI::dbAppendTable()].
#' That can be a method DBI calls internally:
#' an error in [DBI::dbGetQuery()] or [DBI::dbExecute()] names `dbSendQuery()`,
#' or `dbBind()` when `params` are given.
#' The message keeps its format:
#' the step that failed, such as "Failed to fetch row", followed by the message libpq reports.
#'
#' # Fields
#'
#' The following fields are attached to the condition object,
#' each `NULL` when libpq did not supply a value:
#' `sqlstate`, `hint`, `detail`, `context`, `table`, `column`, `datatype`, `constraint`, and `schema`.
#' They map to the corresponding `PG_DIAG_*` fields of libpq's `PQresultErrorField()`.
#' See <https://www.postgresql.org/docs/current/errcodes-appendix.html> for the codes.
#'
#' # Errors without a code
#'
#' An error detected by libpq rather than reported by the server,
#' such as a lost connection,
#' still carries the `RPostgres_error` class but has no `sqlstate`.
#' A lost connection detected outside of running a statement,
#' for instance while quoting, has no call.
#' Errors raised by [DBI::dbConnect()], by [postgresImportLargeObject()] and [postgresExportLargeObject()],
#' and by checks of the arguments in R or C++
#' are ordinary errors without these classes and fields.
#'
#' @examples
#' \dontrun{
#' # Dispatch on a specific SQLSTATE
#' tryCatch(
#'   dbGetQuery(con, "SELECT * FROM no_such_table"),
#'   RPostgres_error_42P01 = function(e) e$sqlstate
#' )
#'
#' # Read the SQLSTATE programmatically
#' cnd <- tryCatch(
#'   dbGetQuery(con, "SELECT * FROM no_such_table"),
#'   RPostgres_error = identity
#' )
#' cnd$sqlstate
#' }
#' @name RPostgres-conditions
NULL

# Build a classed rlang error carrying libpq diagnostic fields and signal it.
# Called from C++ by `DbConnection::result_stop()`.
# `fields` is a named list; any element may be NULL (absent libpq field).
#
# cpp11 evaluates this helper in the global environment,
# so it runs detached from the caller's frames and cannot find the user-facing call.
# The error is therefore raised with `call = NULL`,
# and `rethrow()` around the C++ entry points fills in the call; see `R/rethrow.R`.
signal_pq_error <- function(message, fields = list()) {
  sqlstate <- fields$sqlstate

  # rlang::abort() appends "rlang_error", "error", and "condition" itself.
  classes <- c(
    if (!is.null(sqlstate) && nzchar(sqlstate)) {
      paste0("RPostgres_error_", sqlstate)
    },
    "RPostgres_error"
  )

  rlang::abort(
    message,
    class = classes,
    call = NULL,
    sqlstate = sqlstate,
    hint = fields$hint,
    detail = fields$detail,
    context = fields$context,
    table = fields$table,
    column = fields$column,
    datatype = fields$datatype,
    constraint = fields$constraint,
    schema = fields$schema
  )
}

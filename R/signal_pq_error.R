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
#'
#' # Message
#'
#' The first line of the message is the step that failed, such as "Failed to fetch row",
#' followed by the server's primary message.
#' Each field below that is set follows as an `i` bullet,
#' in place of the `DETAIL:`, `HINT:` and `CONTEXT:` lines of libpq's own text:
#'
#' ```
#' Error in `dbSendQuery()`:
#' ! Failed to fetch row : duplicate key value violates unique constraint "t_pkey"
#' i SQLSTATE: 23505
#' i Detail: Key (id)=(1) already exists.
#' i Schema: public
#' i Table: t
#' i Constraint: t_pkey
#' ```
#'
#' [conditionMessage()] returns all of these lines.
#'
#' # Fields
#'
#' The following fields are attached to the condition object,
#' each `NULL` when libpq did not supply a value:
#' `sqlstate`, `detail`, `hint`, `position`, `context`, `schema`, `table`, `column`, `datatype`, and `constraint`.
#' They map to the corresponding `PG_DIAG_*` fields of libpq's `PQresultErrorField()`;
#' `position` is the character offset into the statement, as a string.
#' See <https://www.postgresql.org/docs/current/errcodes-appendix.html> for the codes.
#'
#' # Errors without a code
#'
#' An error detected by libpq rather than reported by the server,
#' such as a lost connection,
#' still carries the `RPostgres_error` class but has no `sqlstate`.
#' Its message is the step that failed followed by libpq's text, without bullets.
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
# `step` names what failed, such as "Failed to fetch row".
# `message` is that step followed by libpq's full message.
# `fields` is a named list; any element may be NULL (absent libpq field).
#
# cpp11 evaluates this helper in the global environment,
# so it runs detached from the caller's frames and cannot find the user-facing call.
# The error is therefore raised with `call = NULL`,
# and `rethrow()` around the C++ entry points fills in the call; see `R/rethrow.R`.
signal_pq_error <- function(step, message, fields = list()) {
  sqlstate <- fields$sqlstate

  # rlang::abort() appends "rlang_error", "error", and "condition" itself.
  classes <- c(
    if (!is.null(sqlstate) && nzchar(sqlstate)) {
      paste0("RPostgres_error_", sqlstate)
    },
    "RPostgres_error"
  )

  # A server error is printed as its primary text, and the diagnostic fields
  # as bullets below it, instead of libpq's DETAIL, HINT and CONTEXT lines.
  # An error that libpq produced itself has no SQLSTATE and keeps its text.
  body <- NULL
  if (!is.null(sqlstate) && !is.null(fields$primary)) {
    message <- paste0(step, " : ", fields$primary)
    body <- pq_error_bullets(fields)
  }

  rlang::abort(
    message,
    class = classes,
    call = NULL,
    body = body,
    sqlstate = sqlstate,
    detail = fields$detail,
    hint = fields$hint,
    position = fields$position,
    context = fields$context,
    schema = fields$schema,
    table = fields$table,
    column = fields$column,
    datatype = fields$datatype,
    constraint = fields$constraint
  )
}

# One `i` bullet per diagnostic field that is set, in a fixed order.
pq_error_bullets <- function(fields) {
  labels <- c(
    sqlstate = "SQLSTATE",
    detail = "Detail",
    hint = "Hint",
    position = "Position",
    context = "Context",
    schema = "Schema",
    table = "Table",
    column = "Column",
    datatype = "Data type",
    constraint = "Constraint"
  )
  values <- fields[names(labels)]
  set <- !vapply(values, is.null, logical(1))
  # A multi-line value, such as a context with several frames,
  # is indented under its bullet.
  text <- gsub("\n", "\n  ", unlist(values[set]), fixed = TRUE)
  bullets <- paste0(labels[set], ": ", text)
  names(bullets) <- rep("i", length(bullets))
  bullets
}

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
#' in place of the `DETAIL:`, `HINT:`, `QUERY:` and `CONTEXT:` lines of libpq's own text:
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
#' A position is followed by the line of the statement it points into
#' and a caret under the character it points to,
#' like the `LINE n:` excerpt of libpq's text.
#' A line wider than 60 columns is cut around the caret.
#' An error in a statement that the server runs on behalf of the statement sent,
#' such as the string run by `EXECUTE` in PL/pgSQL,
#' shows that internal statement and the excerpt for its position:
#'
#' ```
#' Error in `dbSendQuery()`:
#' ! Failed to fetch row : relation "nope" does not exist
#' i SQLSTATE: 42P01
#' i Internal query: SELECT * FROM nope
#' i Internal position: 15
#'   LINE 1: SELECT * FROM nope
#'                         ^
#' i Context: PL/pgSQL function inline_code_block line 1 at EXECUTE
#' ```
#'
#' [conditionMessage()] returns all of these lines.
#'
#' # Fields
#'
#' The following fields are attached to the condition object,
#' each `NULL` when libpq did not supply a value:
#' `sqlstate`, `detail`, `hint`, `position`, `internal_query`, `internal_position`, `context`,
#' `schema`, `table`, `column`, `datatype`, and `constraint`.
#' They map to the corresponding `PG_DIAG_*` fields of libpq's `PQresultErrorField()`;
#' `position` is the 1-based character offset into the statement, as a string,
#' and `internal_position` the one into `internal_query`.
#' See <https://www.postgresql.org/docs/current/errcodes-appendix.html> for the codes.
#'
#' A warning that arises while the failing call runs,
#' such as a failed attempt to cancel the previous query,
#' is not signaled but travels with an `RPostgres_error`, also one without a code,
#' so that a warning handler or `options(warn = 2)` cannot replace the error.
#' An ordinary error, listed below, drops such warnings.
#' Such warnings are in the `warnings` field, a character vector or `NULL`,
#' and follow the other bullets as `i Warning:` bullets.
#'
#' # Errors without a code
#'
#' An error detected by libpq rather than reported by the server,
#' such as a lost connection,
#' still carries the `RPostgres_error` class but has no `sqlstate`.
#' Its message is the step that failed followed by libpq's text,
#' with no bullets other than those for warnings.
#' A query interrupted while waiting for the server (`"Interrupted."`)
#' and a failure to wait on the connection's socket are classed the same way,
#' without libpq's text.
#' A lost connection detected outside of running a statement,
#' for instance while quoting, has no call.
#' Errors raised by [DBI::dbConnect()], by [postgresImportLargeObject()] and [postgresExportLargeObject()],
#' by using a connection after [DBI::dbDisconnect()],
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
# `statement` is the SQL text the error refers to, or NULL if unknown.
# `warnings` are the warnings queued by the failing call,
# which the error carries instead of signaling them first,
# so that a warning handler or `options(warn = 2)` cannot replace it.
#
# cpp11 evaluates this helper in the global environment,
# so it runs detached from the caller's frames and cannot find the user-facing call.
# The error is therefore raised with `call = NULL`,
# and `rethrow()` around the C++ entry points fills in the call; see `R/rethrow.R`.
signal_pq_error <- function(
  step,
  message,
  fields = list(),
  statement = NULL,
  warnings = character()
) {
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
    body <- pq_error_bullets(fields, statement)
  }
  if (length(warnings) > 0L) {
    # libpq ends its messages with a newline.
    warnings <- sub("\\s+$", "", warnings)
    if (is.null(body)) {
      message <- sub("\\s+$", "", message)
    }
    warning_bullets <- paste0(
      "Warning: ",
      gsub("\n", "\n  ", warnings, fixed = TRUE)
    )
    names(warning_bullets) <- rep("i", length(warnings))
    body <- c(body, warning_bullets)
  } else {
    warnings <- NULL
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
    internal_query = fields$internal_query,
    internal_position = fields$internal_position,
    context = fields$context,
    schema = fields$schema,
    table = fields$table,
    column = fields$column,
    datatype = fields$datatype,
    constraint = fields$constraint,
    warnings = warnings
  )
}

# One `i` bullet per diagnostic field that is set, in a fixed order.
# A position is followed by the line of the statement it points into,
# with a caret below, as in libpq's own message.
pq_error_bullets <- function(fields, statement = NULL) {
  labels <- c(
    sqlstate = "SQLSTATE",
    detail = "Detail",
    hint = "Hint",
    position = "Position",
    internal_query = "Internal query",
    internal_position = "Internal position",
    context = "Context",
    schema = "Schema",
    table = "Table",
    column = "Column",
    datatype = "Data type",
    constraint = "Constraint"
  )
  values <- fields[names(labels)]
  # `[<-` with a list keeps an element that is NULL, `$<-` would drop it.
  values["position"] <- list(pq_with_excerpt(values$position, statement))
  values["internal_position"] <- list(
    pq_with_excerpt(values$internal_position, values$internal_query)
  )
  set <- !vapply(values, is.null, logical(1))
  # A multi-line value, such as a context with several frames,
  # is indented under its bullet.
  text <- gsub("\n", "\n  ", unlist(values[set]), fixed = TRUE)
  bullets <- paste0(labels[set], ": ", text)
  names(bullets) <- rep("i", length(bullets))
  bullets
}

# The position, followed by the excerpt on the lines below it, if there is one.
pq_with_excerpt <- function(position, statement) {
  excerpt <- pq_statement_excerpt(statement, position)
  if (is.null(excerpt)) {
    return(position)
  }
  paste0(position, "\n", excerpt)
}

# The line of `statement` that contains the 1-based character `position`,
# prefixed with its line number, and a caret below that character,
# as libpq prints them.
# A line wider than 60 columns is cut around the caret, marked by "...".
# NULL if the statement is unknown or the position does not fall into it.
pq_statement_excerpt <- function(statement, position) {
  if (is.null(statement) || is.null(position)) {
    return(NULL)
  }
  pos <- suppressWarnings(as.integer(position))
  # NA for a statement that is not valid in its encoding.
  n <- nchar(statement, allowNA = TRUE)
  if (is.na(pos) || is.na(n) || pos < 1L || pos > n + 1L) {
    return(NULL)
  }

  # "\r\n", "\r" and "\n" each end a line.
  breaks <- gregexpr("\r\n|\r|\n", statement)[[1L]]
  ends <- breaks + attr(breaks, "match.length") - 1L
  if (breaks[[1L]] < 0L) {
    breaks <- ends <- integer()
  }
  # A position on a line break belongs to the line that it ends.
  before <- ends < pos
  line_no <- sum(before) + 1L
  start <- max(c(0L, ends[before])) + 1L
  end <- min(c(n + 1L, breaks[!before])) - 1L

  # Only the characters around the caret can be shown,
  # each takes at least one column, except for rare zero-width ones.
  margin <- 200L
  from <- max(start, pos - margin)
  to <- min(end, pos + margin)
  chars <- strsplit(substr(statement, from, to), "", fixed = TRUE)[[1L]]
  chars[chars == "\t"] <- " "
  width <- pmax(nchar(chars, type = "width"), 0L)
  # The caret goes under the character at `pos`, or after the end of the line.
  caret <- sum(width[seq_len(min(pos - from, length(width)))])

  display_size <- 60L
  min_right_cut <- 10L
  # Cut the end first, keeping some context to the right of the caret.
  keep <- cumsum(width) <= max(display_size, caret + min_right_cut)
  cut_end <- to < end || !all(keep)
  chars <- chars[keep]
  width <- width[keep]
  # Then cut the start, if the line is still too wide.
  excess <- sum(width) - display_size
  drop <- if (excess > 0L) which(cumsum(width) >= excess)[[1L]] else 0L
  cut_start <- from > start || drop > 0L
  if (drop > 0L) {
    caret <- caret - sum(width[seq_len(drop)])
    chars <- chars[-seq_len(drop)]
  }

  label <- paste0("LINE ", line_no, ": ")
  prefix <- if (cut_start) "..." else ""
  paste0(
    label,
    prefix,
    paste(chars, collapse = ""),
    if (cut_end) "...",
    "\n",
    strrep(" ", nchar(label) + nchar(prefix) + caret),
    "^"
  )
}

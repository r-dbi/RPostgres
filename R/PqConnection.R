#' @include PqDriver.R
NULL

#' PqConnection and methods.
#'
#' @return `format()` returns a string that describes the connection.
#'   `dbGetInfo()` returns a named list with the connection's database name, host, port, user name,
#'   protocol, server version and backend process ID.
#'   `dbIsValid()` returns a scalar logical.
#'   `show()` prints the connection and returns `NULL`, invisibly.
#'
#' @keywords internal
#' @export
setClass(
  "PqConnection",
  contains = "DBIConnection",
  slots = list(
    ptr = "externalptr",
    bigint = "character",
    timezone = "character",
    timezone_out = "character",
    typnames = "data.frame"
  )
)

# format()
#' @export
#' @rdname PqConnection-class
format.PqConnection <- function(x, ...) {
  if (dbIsValid(x)) {
    info <- dbGetInfo(x)

    if (info$host == "") {
      host <- "socket"
    } else {
      host <- paste0(info$host, ":", info$port)
    }

    details <- paste0(info$dbname, "@", host)
  } else {
    details <- "DISCONNECTED"
  }

  paste0("<PqConnection> ", details)
}

get_data_type <- function(obj) {
  if (is.factor(obj)) {
    return("TEXT")
  }
  if (inherits(obj, "POSIXt")) {
    return("TIMESTAMPTZ")
  }
  if (inherits(obj, "Date")) {
    return("DATE")
  }
  if (inherits(obj, "difftime")) {
    return("TIME")
  }
  if (inherits(obj, "integer64")) {
    return("BIGINT")
  }
  switch(
    typeof(obj),
    integer = "INTEGER",
    double = "DOUBLE PRECISION",
    character = "TEXT",
    logical = "BOOLEAN",
    list = "BYTEA",
    stop("Unsupported type", call. = FALSE)
  )
}

check_tz <- function(timezone) {
  arg_name <- deparse(substitute(timezone))

  tryCatch(
    {
      # Side effect: check if time zone is valid
      lubridate::force_tz(as.POSIXct("2021-03-01 10:40"), timezone)
      timezone
    },
    error = function(e) {
      warning(
        "Invalid time zone '",
        timezone,
        "', ",
        "falling back to local time.\n",
        "Set the `",
        arg_name,
        "` argument to a valid time zone.\n",
        conditionMessage(e),
        call. = FALSE
      )
      ""
    }
  )
}

#' Wait for and return any notifications that return within timeout
#'
#' Once you subscribe to notifications with LISTEN, use this to wait for responses on each channel.
#'
#' @export
#' @param conn a [PqConnection-class] object, produced by [DBI::dbConnect()]
#' @param timeout How long to wait, in seconds.
#'   Default 1
#' @return If a notification was available, a list of:
#' \describe{
#'   \item{channel}{Name of channel}
#'   \item{pid}{PID of notifying server process}
#'   \item{payload}{Content of notification}
#' }
#' If no notifications are available, return NULL
#' @examplesIf postgresHasDefault()
#' library(DBI)
#' library(callr)
#'
#' # listen for messages on the grapevine
#' db_listen <- dbConnect(RPostgres::Postgres())
#' dbExecute(db_listen, "LISTEN grapevine")
#'
#' # Start another process, which sends a message after a delay
#' rp <- r_bg(function() {
#'   library(DBI)
#'   Sys.sleep(0.3)
#'   db_notify <- dbConnect(RPostgres::Postgres())
#'   dbExecute(db_notify, "NOTIFY grapevine, 'psst'")
#'   dbDisconnect(db_notify)
#' })
#'
#' # Sleep until we get the message
#' n <- NULL
#' while (is.null(n)) {
#'   n <- RPostgres::postgresWaitForNotify(db_listen, 60)
#' }
#' stopifnot(n$payload == 'psst')
#'
#' # Tidy up
#' rp$wait()
#' dbDisconnect(db_listen)
postgresWaitForNotify <- function(conn, timeout = 1) {
  out <- connection_wait_for_notify(conn@ptr, timeout)
  if ('pid' %in% names(out)) out else NULL
}

#' Return whether a transaction is ongoing
#'
#' Detect whether the transaction is active for the given connection.
#' A transaction might be started with [dbBegin()] or wrapped within [DBI::dbWithTransaction()].
#' @export
#' @param conn a [PqConnection-class] object, produced by [DBI::dbConnect()]
#' @return A boolean, indicating if a transaction is ongoing.
postgresIsTransacting <- function(conn) {
  connection_is_transacting(conn@ptr)
}


#' Imports a large object from file
#'
#' Returns an object identifier (Oid) for the imported large object.
#' This function must be called within a transaction.
#'
#' @export
#' @param conn a [PqConnection-class] object, produced by [DBI::dbConnect()]
#' @param filepath a path to the large object to import
#' @param oid the oid to write to.
#'   Defaults to 0 which assigns an unused oid
#' @return the identifier of the large object, an integer
#' @examples
#' \dontrun{
#' con <- postgresDefault()
#' filepath <- 'your_image.png'
#' dbWithTransaction(con, {
#'   oid <- postgresImportLargeObject(con, filepath)
#' })
#' }
postgresImportLargeObject <- function(conn, filepath = NULL, oid = 0) {
  if (!postgresIsTransacting(conn)) {
    stopc("Cannot import a large object outside of a transaction")
  }

  if (is.null(filepath)) {
    stopc("'filepath' cannot be NULL")
  }
  if (is.null(oid)) {
    stopc("'oid' cannot be NULL")
  }
  if (is.na(oid)) {
    stopc("'oid' cannot be NA")
  }
  if (oid < 0) {
    stopc("'oid' cannot be negative")
  }

  connection_import_lo_from_file(conn@ptr, filepath, oid)
}

#' Exports a large object to file
#'
#' Exports a large object from the database to a file on disk.
#' This function uses PostgreSQL's `lo_export()` function
#' which efficiently streams the data directly to disk without loading it into memory,
#' making it suitable for very large objects (GB+) that would cause memory issues with `lo_get()`.
#' This function must be called within a transaction.
#'
#' @export
#' @param conn a [PqConnection-class] object, produced by [DBI::dbConnect()]
#' @param oid the object identifier (Oid) of the large object to export
#' @param filepath a path where the large object should be exported
#' @return invisible NULL on success, or stops with an error
#' @examples
#' \dontrun{
#' con <- postgresDefault()
#' filepath <- 'your_image.png'
#' dbWithTransaction(con, {
#'   oid <- postgresImportLargeObject(con, filepath)
#' })
#' # Later, export the large object back to a file
#' dbWithTransaction(con, {
#'   postgresExportLargeObject(con, oid, 'exported_image.png')
#' })
#' }
postgresExportLargeObject <- function(conn, oid, filepath) {
  if (!postgresIsTransacting(conn)) {
    stopc("Cannot export a large object outside of a transaction")
  }

  if (is.null(oid)) {
    stopc("'oid' cannot be NULL")
  }
  if (is.na(oid)) {
    stopc("'oid' cannot be NA")
  }
  if (oid < 0) {
    stopc("'oid' cannot be negative")
  }

  connection_export_lo_to_file(conn@ptr, oid, filepath)
  invisible()
}

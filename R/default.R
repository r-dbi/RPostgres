#' Check if default database is available.
#'
#' RPostgres examples and tests connect to a default database via `dbConnect(`[RPostgres::Postgres()]`)`.
#' This function checks if that database is available, and if not, displays an informative message.
#'
#' Outside an interactive session, as in `R CMD check`, tests and knitr,
#' a failed connection is remembered for the rest of the R session,
#' and later calls with the same arguments and the same `PG*` environment variables
#' fail at once instead of trying to connect again.
#' Once a call without arguments has failed, so do calls whose arguments
#' cannot make the connection succeed:
#' `bigint`, `check_interrupts`, `timezone`, `timezone_out` and `application_name`.
#' Without a server, each attempt can take seconds on some platforms,
#' and tests, examples and vignettes call these functions many times.
#' A successful connection is never remembered.
#' To try again after starting a server in the same session,
#' call [dbConnect()] directly.
#'
#' @return `postgresHasDefault()` returns `TRUE` if a connection to the default database succeeds,
#'   and `FALSE` otherwise.
#'   `postgresDefault()` returns a connection object of class [PqConnection-class],
#'   and signals a testthat skip condition if the connection fails.
#' @param ... Additional arguments passed on to [dbConnect()]
#' @export
#' @examples
#' if (postgresHasDefault()) {
#'   db <- postgresDefault()
#'   print(dbListTables(db))
#'   dbDisconnect(db)
#' } else {
#'   message("No database connection.")
#' }
postgresHasDefault <- function(...) {
  tryCatch(
    {
      con <- connect_default(...)
      dbDisconnect(con)
      TRUE
    },
    error = function(...) {
      message(
        "Could not initialise default postgres database. If postgres is running\n",
        "check that the environment variables PGHOST, PGPORT, \n",
        "PGUSER, PGPASSWORD, and PGDATABASE, are defined and\n",
        "point to your database."
      )
      FALSE
    }
  )
}

#' @description
#' `postgresDefault()` works similarly but returns a connection on success and throws a testthat skip condition on failure,
#' making it suitable for use in tests.
#' @export
#' @rdname postgresHasDefault
postgresDefault <- function(...) {
  tryCatch(
    {
      connect_default(...)
    },
    error = function(...) {
      testthat::skip("Test database not available")
    }
  )
}

# Failed attempts to connect to the default database in this session,
# each as the key that default_key() returns.
default_failures <- new.env(parent = emptyenv())
default_failures$keys <- list()

# Connects to the default database,
# or fails at once where the same attempt failed before in a non-interactive session.
# A refused connection to localhost takes about two seconds per address on Windows,
# and the tests, examples and vignettes probe the default database about a hundred times.
connect_default <- function(...) {
  if (rlang::is_interactive()) {
    return(dbConnect(Postgres(), ...))
  }

  key <- default_key(...)
  plain <- default_key()
  arg_names <- names(key$args)
  neutral <- length(arg_names) == length(key$args) &&
    all(arg_names %in% default_neutral_args)
  if (default_failed(key) || (neutral && default_failed(plain))) {
    stop(
      "Connecting to the default database failed earlier in this session.",
      call. = FALSE
    )
  }

  tryCatch(
    dbConnect(Postgres(), ...),
    error = function(e) {
      default_remember_failure(key)
      # Finds out whether the default database is out of reach,
      # so that the next calls with neutral arguments fail at once.
      if (neutral && !identical(key, plain)) {
        tryCatch(
          dbDisconnect(dbConnect(Postgres())),
          error = function(e) default_remember_failure(plain)
        )
      }
      stop(e)
    }
  )
}

default_remember_failure <- function(key) {
  default_failures$keys <- c(default_failures$keys, list(key))
}

default_failed <- function(key) {
  for (failed in default_failures$keys) {
    if (identical(failed, key)) {
      return(TRUE)
    }
  }
  FALSE
}

# Arguments of dbConnect() that act only once the connection is established,
# or only label it, so that they cannot make a connection succeed
# where the same connection without them failed.
default_neutral_args <- c(
  "bigint",
  "check_interrupts",
  "timezone",
  "timezone_out",
  "application_name"
)

# What decides where a connection to the default database goes:
# the arguments, and the environment variables that libpq reads, which all start with PG.
default_key <- function(...) {
  env <- Sys.getenv()
  env <- env[grepl("^PG", names(env))]
  list(args = list(...), env = as.list(env[order(names(env))]))
}

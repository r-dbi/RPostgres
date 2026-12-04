#' Check if default database is available.
#'
#' RPostgres examples and tests connect to a default database via `dbConnect(`[RPostgres::Postgres()]`)`.
#' This function checks if that database is available, and if not, displays an informative message.
#'
#' Outside an interactive session, as in `R CMD check`, tests and knitr,
#' a failed connection is remembered for 60 seconds,
#' and later calls within that time with the same arguments
#' and the same `PG*` environment variables
#' fail at once with the same error instead of trying to connect again.
#' Once a call without arguments has failed, so do calls whose arguments
#' cannot make the connection succeed:
#' `bigint`, `check_interrupts`, `timezone`, `timezone_out` and `application_name`.
#' Without a server, each attempt can take seconds on some platforms,
#' and tests, examples and vignettes call these functions many times.
#' A successful connection is never remembered,
#' and nothing is remembered when the environment variable
#' `RPOSTGRES_REQUIRE_SERVER` is `"true"`.
#' To try again at once after starting a server,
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
# each as a list of the key that default_key() returns, the error,
# and the time of the failure.
default_failures <- new.env(parent = emptyenv())
default_failures$entries <- list()

# Connects to the default database,
# or fails at once with the earlier error where the same attempt failed before.
# A refused connection to localhost takes about four seconds on Windows,
# and the tests, examples and vignettes probe the default database about a hundred times.
connect_default <- function(...) {
  if (!default_cache_active()) {
    return(default_connect(...))
  }

  key <- default_key(...)
  plain <- default_key()
  arg_names <- names(key$args)
  neutral <- length(arg_names) == length(key$args) &&
    all(arg_names %in% default_neutral_args)
  failure <- default_failure(key)
  if (is.null(failure) && neutral) {
    failure <- default_failure(plain)
  }
  if (!is.null(failure)) {
    stop(failure)
  }

  tryCatch(
    default_connect(...),
    error = function(e) {
      default_remember_failure(key, e)
      # Finds out whether the default database is out of reach,
      # so that the next calls with neutral arguments fail at once.
      if (neutral && !identical(key, plain)) {
        tryCatch(
          dbDisconnect(default_connect()),
          error = function(e) default_remember_failure(plain, e)
        )
      }
      stop(e)
    }
  )
}

default_connect <- function(...) {
  dbConnect(Postgres(), ...)
}

# Failures are remembered outside interactive sessions,
# where many attempts follow each other, as in tests, examples and vignettes.
# CI sets RPOSTGRES_REQUIRE_SERVER, and there every attempt connects,
# so that a server that starts late fails tests rather than skipping them.
default_cache_active <- function() {
  !identical(Sys.getenv("RPOSTGRES_REQUIRE_SERVER"), "true") &&
    !rlang::is_interactive()
}

default_remember_failure <- function(key, error) {
  default_failures$entries <- c(
    default_failures$entries,
    list(list(key = key, error = error, time = Sys.time()))
  )
}

# How long a failed attempt is remembered, in seconds.
default_failure_expiry <- 60

# Returns the error of an earlier failed attempt with this key
# that has not expired yet, or NULL.
# Drops expired entries.
default_failure <- function(key, now = Sys.time()) {
  age <- vapply(
    default_failures$entries,
    function(entry) as.numeric(difftime(now, entry$time, units = "secs")),
    numeric(1)
  )
  default_failures$entries <- default_failures$entries[
    age < default_failure_expiry
  ]

  for (entry in default_failures$entries) {
    if (identical(entry$key, key)) {
      return(entry$error)
    }
  }
  NULL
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

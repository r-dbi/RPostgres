#' Check if default database is available.
#'
#' RPostgres examples and tests connect to a default database via
#' `postgresDefault()`.
#' `postgresHasDefault()` checks if that database is available,
#' and if not, displays an informative message.
#'
#' Both functions first call `dbConnect(`[RPostgres::Postgres()]`, ...)`,
#' which leaves every unset connection parameter to libpq:
#' the `PGHOST`, `PGPORT`, `PGUSER`, `PGPASSWORD`, `PGDATABASE`
#' and other `PG*` environment variables, `~/.pgpass`,
#' and the defaults libpq was built with.
#' See <https://www.postgresql.org/docs/current/libpq-envars.html>.
#'
#' The libpq that RPostgres uses may look for the local server's socket
#' in another directory than the server and `psql` use,
#' for instance `/tmp` instead of `/var/run/postgresql`.
#' If that first attempt reaches no server at all and no host is given,
#' neither in `...` (`host`, `hostaddr`, `service`)
#' nor in the `PGHOST`, `PGHOSTADDR` or `PGSERVICE` environment variables,
#' both functions also try, in this order:
#'
#' - the socket directories `/var/run/postgresql`, `/private/tmp` and `/tmp`,
#'   each only if it holds a socket file for the port,
#' - `host = "localhost"`.
#'
#' These extra attempts use `connect_timeout = 5`
#' unless `connect_timeout` or `PGCONNECT_TIMEOUT` is set.
#' A server that answers with an error, such as a failed authentication
#' or a missing database, ends the search.
#' The attempts run with `LANGUAGE=en`, on a best-effort basis,
#' so that libpq's messages can be told apart;
#' a message that is still translated means no fallback.
#'
#' Other PostgreSQL clients, such as sqlx for Rust and pgx for Go,
#' look for the local server in the same places.
#' These extra attempts are not made on Windows,
#' where libpq connects to `localhost` by default.
#' Unlike `dbConnect()`, which is fully deterministic,
#' these functions are meant for examples and tests only.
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
    error = function(e) {
      message(
        "Could not connect to the default PostgreSQL database.\n",
        conditionMessage(e),
        "\n",
        "Set the PGHOST, PGPORT, PGUSER, PGPASSWORD and PGDATABASE ",
        "environment variables as needed, see ",
        "https://www.postgresql.org/docs/current/libpq-envars.html."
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

connect_default <- function(...) {
  # Keep NULL arguments: `timezone = NULL` differs from the default.
  # connect_host() replaces a `host = NULL` entry.
  args <- list(...)
  hosts <- default_host_candidates(args)

  errors <- character()
  while (length(hosts) > 0) {
    host <- hosts[[1]]
    hosts <- hosts[-1]
    # Best effort: English messages, so that is_connection_failure() can read
    # them. gettext reads LANGUAGE on each call, but glibc caches translations,
    # so a message translated earlier in the process may stay translated.
    con <- withr::with_envvar(
      c(LANGUAGE = "en"),
      tryCatch(connect_host(host, args), error = identity)
    )
    if (!inherits(con, "error")) {
      the$default_host <- host
      return(con)
    }

    message <- conditionMessage(con)
    label <- if (is.null(host)) "libpq defaults" else paste0("host ", host)
    first_line <- trimws(strsplit(message, "\n", fixed = TRUE)[[1]][[1]])
    errors[[length(errors) + 1]] <- paste0("* ", label, ": ", first_line)

    # A server that answered (wrong password, missing database, bad option)
    # is the one meant, so do not look for another one.
    if (!is_connection_failure(message)) {
      break
    }
    # Do not try the socket directory libpq has just tried.
    if (is.null(host)) {
      tried <- function(h) {
        grepl(paste0("\"", h, "/.s.PGSQL."), message, fixed = TRUE)
      }
      hosts <- Filter(Negate(tried), hosts)
    }
  }

  stop(paste(errors, collapse = "\n"), call. = FALSE)
}

connect_host <- function(host, args) {
  if (!is.null(host)) {
    args$host <- host
    if (
      is.null(args[["connect_timeout"]]) &&
        !nzchar(Sys.getenv("PGCONNECT_TIMEOUT"))
    ) {
      args$connect_timeout <- "5"
    }
  }
  do.call(dbConnect, c(list(Postgres()), args))
}

# libpq's messages when no server could be reached at all.
# With translated messages, this does not match, and there is no fallback.
is_connection_failure <- function(message) {
  grepl(
    "Is the server running|Connection refused|No such file or directory|could not translate host name|timeout expired",
    message
  )
}

# The first candidate, `NULL`, leaves the host to libpq.
# The others are only tried when nothing selects a host.
default_host_candidates <- function(args) {
  if (has_default_target(args) || .Platform$OS.type == "windows") {
    return(list(NULL))
  }

  socket <- paste0(".s.PGSQL.", default_port(args[["port"]]))
  dirs <- c("/var/run/postgresql", "/private/tmp", "/tmp")
  dirs <- dirs[file.exists(file.path(dirs, socket))]

  c(list(NULL), as.list(dirs), list("localhost"))
}

# The first port of a list such as "5432,5433", as libpq would use first.
default_port <- function(port = NULL) {
  if (is.null(port)) {
    port <- Sys.getenv("PGPORT")
  }
  port <- trimws(strsplit(as.character(port), ",", fixed = TRUE)[[1]][1])
  if (is.na(port) || !nzchar(port)) {
    port <- "5432"
  }
  port
}

has_default_target <- function(args) {
  arg_names <- c("host", "hostaddr", "service")
  if (any(lengths(args[intersect(names(args), arg_names)]) > 0)) {
    return(TRUE)
  }
  env_vars <- c("PGHOST", "PGHOSTADDR", "PGSERVICE")
  any(nzchar(Sys.getenv(env_vars)))
}

# Internal, for tests only: holds the host of the last successful
# connect_default() call (`NULL` for libpq's defaults).
# It is not tied to PGHOST or the port and never cleared,
# so it is only meant for one test run with fixed settings.
the <- new.env(parent = emptyenv())

# Connection arguments for code that cannot call postgresDefault(),
# such as a DBItest context: the host a fallback found, or none.
postgres_default_args <- function() {
  if (!exists("default_host", envir = the)) {
    try(dbDisconnect(connect_default()), silent = TRUE)
  }
  host <- get0("default_host", envir = the)
  if (is.null(host)) NULL else list(host = host)
}

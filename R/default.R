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
#' If that first attempt fails and no host is given,
#' neither in `...` (`host`, `hostaddr`, `service`)
#' nor in the `PGHOST`, `PGHOSTADDR` or `PGSERVICE` environment variables,
#' both functions also try, in this order:
#'
#' - the socket directories `/var/run/postgresql`, `/private/tmp` and `/tmp`,
#'   each only if it holds a socket file for the port,
#' - `host = "localhost"`.
#'
#' Other PostgreSQL clients, such as sqlx for Rust and pgx for Go,
#' look for the local server in the same places.
#' These extra attempts are not made on Windows,
#' where libpq connects to `localhost` by default.
#' Unlike `dbConnect()`, which is fully deterministic,
#' these functions are meant for examples and tests only.
#'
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
  args <- list(...)
  hosts <- default_host_candidates(args)

  errors <- character()
  for (host in hosts) {
    con <- tryCatch(
      connect_host(host, ...),
      error = function(e) {
        label <- if (is.null(host)) "libpq defaults" else paste0("host ", host)
        errors[[length(errors) + 1]] <<- paste0(
          "* ",
          label,
          ": ",
          trimws(conditionMessage(e))
        )
        NULL
      }
    )
    if (!is.null(con)) {
      return(con)
    }
  }

  stop(paste(errors, collapse = "\n"), call. = FALSE)
}

connect_host <- function(host, ...) {
  if (is.null(host)) {
    dbConnect(Postgres(), ...)
  } else {
    dbConnect(Postgres(), ..., host = host)
  }
}

# The first candidate, `NULL`, leaves the host to libpq.
# The others are only tried when nothing selects a host.
default_host_candidates <- function(args) {
  if (has_default_target(args) || .Platform$OS.type == "windows") {
    return(list(NULL))
  }

  port <- args[["port"]]
  if (is.null(port)) {
    port <- Sys.getenv("PGPORT", "5432")
  }
  socket <- paste0(".s.PGSQL.", port)
  dirs <- c("/var/run/postgresql", "/private/tmp", "/tmp")
  dirs <- dirs[file.exists(file.path(dirs, socket))]

  c(list(NULL), as.list(dirs), list("localhost"))
}

has_default_target <- function(args) {
  arg_names <- c("host", "hostaddr", "service")
  if (any(lengths(args[intersect(names(args), arg_names)]) > 0)) {
    return(TRUE)
  }
  env_vars <- c("PGHOST", "PGHOSTADDR", "PGSERVICE")
  any(nzchar(Sys.getenv(env_vars)))
}

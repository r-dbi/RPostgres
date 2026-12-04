# Gives a test an empty cache of failed connections to the default database,
# with caching active as in a non-interactive session,
# and restores the cache afterwards.
local_default_cache <- function(.env = parent.frame()) {
  cache <- get("default_failures", envir = asNamespace("RPostgres"))
  old <- cache$entries
  cache$entries <- list()
  withr::defer(cache$entries <- old, envir = .env)
  withr::local_envvar(
    RPOSTGRES_REQUIRE_SERVER = NA,
    .local_envir = .env
  )
  withr::local_options(rlang_interactive = FALSE, .local_envir = .env)
}

# Replaces the connection to the default database with one that always fails,
# and returns a function that lists the arguments of each attempt.
local_failing_connect <- function(.env = parent.frame()) {
  attempts <- list()
  testthat::local_mocked_bindings(
    default_connect = function(...) {
      attempts[[length(attempts) + 1]] <<- list(...)
      stop("connection refused")
    },
    .package = "RPostgres",
    .env = .env
  )
  function() attempts
}

# Restore the user-facing call on errors raised from C++.
#
# Server errors are signalled by `signal_pq_error()` (see `R/signal_pq_error.R`),
# which `DbConnection::result_stop()` calls through a `cpp11::function`.
# cpp11 evaluates that call in the global environment,
# so the condition is created detached from the frames of the DBI verb and its `call` is empty.
#
# The condition survives the trip back through C++ because R finds its handlers when it is signalled,
# while the C++ frames are still on the stack:
# the calling handler installed here runs first, before anything unwinds.
# It sets the call and signals the same condition again with `stop()`,
# which jumps to the user's handler or to the top level.
# cpp11's unwind protection intercepts that jump at the C++ frames,
# runs their destructors, and resumes it past the `.Call()` boundary.
# The class, the fields and the backtrace captured by `rlang::abort()` stay as they were;
# only the `call` changes.
#
# `rethrow()` wraps the cpp11 entry points that can raise an `RPostgres_error`.
#
# Base `withCallingHandlers()` rather than `rlang::try_fetch()`:
# it runs on every `dbFetch()`, and costs about 2 instead of 12 microseconds.
rethrow <- function(expr, call = dbi_call(parent.frame())) {
  withCallingHandlers(
    expr,
    RPostgres_error = function(cnd) {
      cnd$call <- call
      stop(cnd)
    }
  )
}

# The call that invoked the frame `env`, normally a DBI method.
# S4 wraps a method that has extra formals, such as `dbSendQuery()`'s `immediate`,
# in a `.local()` closure; the call above that one is the DBI verb.
dbi_call <- function(env) {
  i <- which(vapply(sys.frames(), identical, logical(1), env))
  if (length(i) == 0L) {
    return(NULL)
  }
  i <- max(i)
  call <- sys.call(i)
  if (is.call(call) && identical(call[[1L]], quote(.local))) {
    call <- sys.call(sys.parents()[[i]])
  }
  call
}

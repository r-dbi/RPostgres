#ifndef __RPOSTGRES_DEFERRED_WARNINGS__
#define __RPOSTGRES_DEFERRED_WARNINGS__

#include <string>

// Warnings raised while C++ code holds a result or a connection
// are queued here instead of being signaled right away.
// Signaling a warning runs R calling handlers,
// which may clear the result or close the connection under our feet.
// The entry points in result.cpp and connection.cpp signal the queued warnings
// after the C++ work is done, just before returning to R.
// An error raised by DbConnection::result_stop() signals them before the error,
// once it has copied what it needs, since the entry point does not get to.
// Modeled after r-dbi/RMariaDB#632.
void defer_warning(const std::string& msg);

// Drops the warnings left by an earlier call that failed before signaling.
// Call at the start of each entry point that signals deferred warnings,
// so that they never surface in an unrelated later call.
void clear_deferred_warnings();

// Signals and clears all warnings queued by the current call.
// Call only when no C++ object state is touched afterwards:
// a calling handler may free it, and with options(warn = 2)
// the first warning becomes an error that unwinds the caller.
void raise_deferred_warnings();

// While an instance lives, defer_warning() drops its warning.
// Destructors that may run during garbage collection create one,
// so that a collection inside another call does not queue a warning
// that would then surface in that unrelated call.
class DeferredWarningsSuppressor {
public:
  DeferredWarningsSuppressor();
  ~DeferredWarningsSuppressor();
};

#endif

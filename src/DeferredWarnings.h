#ifndef __RPOSTGRES_DEFERRED_WARNINGS__
#define __RPOSTGRES_DEFERRED_WARNINGS__

#include <string>
#include <vector>

// Warnings raised while C++ code holds a result or a connection
// are queued here instead of being signaled right away.
// Signaling a warning runs R calling handlers,
// which may clear the result or close the connection under our feet.
// The entry points in result.cpp and connection.cpp signal the queued warnings
// after the C++ work is done, just before returning to R.
// An error raised from C++ carries them instead, see take_deferred_warnings().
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

// Returns and clears all warnings queued by the current call, without signaling.
// An error raised from C++ carries them in its message,
// because the entry point that would signal them is not reached,
// and signaling them before the error would let a warning handler
// or options(warn = 2) replace the error.
std::vector<std::string> take_deferred_warnings();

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

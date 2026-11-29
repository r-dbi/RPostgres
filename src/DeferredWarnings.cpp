#include "pch.h"
#include "DeferredWarnings.h"

// R calls into the library from its main thread only.
static std::vector<std::string> deferred_warnings;
static int suppress_depth = 0;

void defer_warning(const std::string& msg) {
  if (suppress_depth > 0) {
    return;
  }
  deferred_warnings.push_back(msg);
}

void clear_deferred_warnings() {
  deferred_warnings.clear();
}

void raise_deferred_warnings() {
  // Take ownership first, so that the queue is empty
  // even if a warning is turned into an error.
  std::vector<std::string> warnings;
  warnings.swap(deferred_warnings);

  for (const auto& msg : warnings) {
    cpp11::warning("%s", msg.c_str());
  }
}

std::vector<std::string> take_deferred_warnings() {
  std::vector<std::string> warnings;
  warnings.swap(deferred_warnings);
  return warnings;
}

DeferredWarningsSuppressor::DeferredWarningsSuppressor() {
  ++suppress_depth;
}

DeferredWarningsSuppressor::~DeferredWarningsSuppressor() {
  --suppress_depth;
}

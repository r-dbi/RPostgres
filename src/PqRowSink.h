#ifndef RPOSTGRES_PQROWSINK_H
#define RPOSTGRES_PQROWSINK_H

#include <libpq-fe.h>
#include <string>
#include <vector>
#include "DbColumnDataType.h"

// Receives the rows that PqResultImpl::fetch_into() reads from the server.
// The fetch loop owns every PGresult; a sink only reads from it.
//
// fetch_into() checks for user interrupts every 1024 rows,
// so a sink does not check for them itself.
// A sink may throw a C++ exception, but must not longjmp past C++ objects:
// call R through cpp11 or cpp11::unwind_protect().
// After a throw, the sink is discarded,
// and the row that append() failed on is delivered again by the next fetch.
class PqRowSink {
public:
  virtual ~PqRowSink() {}

  // Called once per fetch_into(), before the first append(),
  // with the column cache as the last step() left it:
  // names, type OIDs, type modifiers (PQfmod()), and R data types.
  // The type modifiers come from the first result that described the columns;
  // later results are checked for the same names and OIDs only.
  // The cache is final then, with one exception:
  // for an immediate multi-statement query whose first row-bearing result has
  // no columns, a later statement fills the cache during the loop.
  // The sink keeps the columns it got here,
  // zero for the data frame sink (pinned in test-immediate.R).
  virtual void begin(
    const std::vector<std::string>& names,
    const std::vector<Oid>& oids,
    const std::vector<int>& fmods,
    const std::vector<DATA_TYPE>& types
  ) {}

  // Called with every row-bearing result.
  // Today each such result holds exactly one row (single-row mode).
  // `res` is cleared right after the call,
  // so the sink copies what it needs and keeps no pointer into it.
  // TODO: Before PQsetChunkedRowsMode() is used,
  // fetch_into() must keep a row offset into a result that holds more rows
  // than remaining() allows, e.g. append(res, first_row, n_rows),
  // since the loop checks remaining() only before each append().
  virtual void append(const PGresult* res) = 0;

  // Rows the sink still accepts, -1 for unbounded.
  // This is the only limit of the fetch loop, which stops when it returns 0.
  virtual int remaining() const = 0;
};

#endif  // RPOSTGRES_PQROWSINK_H

#ifndef RPOSTGRES_PQROWSINK_H
#define RPOSTGRES_PQROWSINK_H

#include "DbColumnDataType.h"

// Receives the rows that PqResultImpl::fetch_into() reads from the server.
// The fetch loop owns every PGresult; a sink only reads from it.
class PqRowSink {
public:
  virtual ~PqRowSink() {}

  // Called once per fetch_into(), before the first row,
  // when the column type cache is final for this execution.
  // `spec` describes the columns: the prepared statement's description,
  // or the current result for an immediate query.
  // It is NULL if an immediate query has already completed.
  virtual void begin(
    const PGresult* spec,
    const std::vector<DATA_TYPE>& types
  ) {}

  // Called with every row-bearing result:
  // one row in single-row mode, possibly more in chunked rows mode.
  // `res` is cleared right after the call,
  // so the sink copies what it needs and keeps no pointer into it.
  virtual void append(const PGresult* res) = 0;

  // Rows the sink still accepts, -1 for unbounded.
  // The fetch loop stops when this returns 0.
  virtual int remaining() const = 0;
};

#endif  // RPOSTGRES_PQROWSINK_H

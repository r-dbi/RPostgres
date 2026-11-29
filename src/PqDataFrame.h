#ifndef RPOSTGRES_PQDATAFRAME_H
#define RPOSTGRES_PQDATAFRAME_H

#include "DbDataFrame.h"
#include "PqResultSource.h"
#include "PqRowSink.h"

class PqDataFrame : public DbDataFrame {
public:
  PqDataFrame(
    PqResultSource* result_source,
    const std::vector<std::string>& names,
    const int n_max_,
    const std::vector<DATA_TYPE>& types
  );
  ~PqDataFrame();
};

// Row sink that collects the fetched rows into a data frame.
// It is the result source of its own PqDataFrame,
// pointing it at the row of the PGresult being appended.
class PqDataFrameSink : public PqRowSink, public PqResultSource {
  const int n_max;
  int n;
  const PGresult* res;
  int row;
  PqDataFrame data;

public:
  PqDataFrameSink(
    const std::vector<std::string>& names,
    const int n_max_,
    const std::vector<DATA_TYPE>& types
  );

  // PqRowSink
  void append(const PGresult* res_);
  int remaining() const;

  // PqResultSource
  const PGresult* get_result();
  int get_row();

  cpp11::list get_data();
};

#endif  // RPOSTGRES_PQDATAFRAME_H

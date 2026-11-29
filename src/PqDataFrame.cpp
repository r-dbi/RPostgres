#include "pch.h"
#include <algorithm>
#include "PqDataFrame.h"
#include "PqColumnDataSourceFactory.h"

PqDataFrame::PqDataFrame(
  PqResultSource* result_source,
  const std::vector<std::string>& names,
  const int n_max_,
  const std::vector<DATA_TYPE>& types
)
    : DbDataFrame(
        new PqColumnDataSourceFactory(result_source, types),
        names,
        n_max_,
        types
      ) {}

PqDataFrame::~PqDataFrame() {}

PqDataFrameSink::PqDataFrameSink(
  const std::vector<std::string>& names,
  const int n_max_,
  const std::vector<DATA_TYPE>& types
)
    : n_max(n_max_),
      n(0),
      res(NULL),
      row(0),
      data(this, names, n_max_, types) {}

void PqDataFrameSink::append(const PGresult* res_) {
  res = res_;
  const int ntuples = PQntuples(res);
  for (row = 0; row < ntuples; ++row) {
    data.set_col_values();
    data.advance();
    ++n;
  }
  res = NULL;
  row = 0;
}

int PqDataFrameSink::remaining() const {
  if (n_max < 0) {
    return -1;
  }
  return std::max(n_max - n, 0);
}

const PGresult* PqDataFrameSink::get_result() {
  return res;
}

int PqDataFrameSink::get_row() {
  return row;
}

cpp11::list PqDataFrameSink::get_data() {
  return data.get_data();
}

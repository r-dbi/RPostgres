#ifndef RPOSTGRES_PQCOLUMNDATASOURCE_H
#define RPOSTGRES_PQCOLUMNDATASOURCE_H

#include <string>

#include "DbColumnDataSource.h"

class PqResultSource;
class PqColumnDataSourceFactory;

class PqColumnDataSource : public DbColumnDataSource {
  PqResultSource* result_source;
  const DATA_TYPE dt;
  mutable int n_parse_failures;
  mutable std::string first_parse_failure;

public:
  PqColumnDataSource(
    PqResultSource* result_source_,
    const DATA_TYPE dt_,
    const int j
  );
  virtual ~PqColumnDataSource();

public:
  virtual DATA_TYPE get_data_type() const;
  virtual DATA_TYPE get_decl_data_type() const;

  virtual bool is_null() const;

  virtual int fetch_bool() const;
  virtual int fetch_int() const;
  virtual int64_t fetch_int64() const;
  virtual double fetch_real() const;
  virtual SEXP fetch_string() const;
  virtual SEXP fetch_blob() const;
  virtual double fetch_date() const;
  virtual double fetch_datetime_local() const;
  virtual double fetch_datetime() const;
  virtual double fetch_time() const;

  virtual void warn_parse_failures(const std::string& name) const;

private:
  static double convert_datetime(const char* val);
  PGresult* get_result() const;
  const char* get_result_value() const;
};

#endif  // RPOSTGRES_PQCOLUMNDATASOURCE_H

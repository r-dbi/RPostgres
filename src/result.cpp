#include "pch.h"
#include "RPostgres_types.h"
#include "PqResult.h"
#include "DeferredWarnings.h"

[[cpp11::register]]
cpp11::external_pointer<DbResult> result_create(
  cpp11::external_pointer<DbConnectionPtr> con,
  std::string sql,
  bool immediate
) {
  clear_deferred_warnings();

  (*con)->check_connection();
  if ((*con)->has_query()) {
    // Before any C++ work: a calling handler may clear the previous result
    // or close the connection, both are checked again below.
    cpp11::warning(
      std::string("Closing open result set, cancelling previous query")
    );
    if (con.get() == NULL) {
      cpp11::stop("Invalid connection");
    }
    (*con)->check_connection();
  }

  DbResult* res = PqResult::create_and_send_query(*con, sql, immediate);
  cpp11::external_pointer<DbResult> out(res, true);
  try {
    raise_deferred_warnings();
  } catch (...) {
    // A warning turned into an error (warn = 2, an exiting handler):
    // the caller never sees the result, release it now
    // so that it does not stay the connection's current result.
    out.reset();
    throw;
  }
  return out;
}

[[cpp11::register]]
void result_release(cpp11::external_pointer<DbResult> res) {
  clear_deferred_warnings();
  DbResult* pRes = res.get();
  if (pRes != NULL) {
    // Outside the destructor, which drops warnings
    pRes->deactivate();
  }
  res.reset();
  raise_deferred_warnings();
}

[[cpp11::register]]
bool result_valid(cpp11::external_pointer<DbResult> res_) {
  DbResult* res = res_.get();
  return res != NULL && res->is_active();
}

[[cpp11::register]]
cpp11::list result_fetch(DbResult* res, const int n) {
  clear_deferred_warnings();
  cpp11::list out = res->fetch(n);
  raise_deferred_warnings();
  return out;
}

[[cpp11::register]]
void result_bind(DbResult* res, cpp11::list params) {
  clear_deferred_warnings();
  res->bind(params);
  raise_deferred_warnings();
}

[[cpp11::register]]
bool result_has_completed(DbResult* res) {
  return res->complete();
}

[[cpp11::register]]
int result_rows_fetched(DbResult* res) {
  return res->n_rows_fetched();
}

[[cpp11::register]]
int result_rows_affected(DbResult* res) {
  return res->n_rows_affected();
}

[[cpp11::register]]
cpp11::list result_column_info(DbResult* res) {
  return res->get_column_info();
}

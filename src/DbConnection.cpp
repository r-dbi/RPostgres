#include "pch.h"
#include "DbConnection.h"
#include "encode.h"
#include "DbResult.h"
#include "DeferredWarnings.h"

#ifdef _WIN32
#include <winsock2.h>
#else
#include <sys/select.h>
#endif

DbConnection::DbConnection(
  std::vector<std::string> keys,
  std::vector<std::string> values,
  bool check_interrupts
)
    : pCurrentResult_(NULL),
      transacting_(false),
      check_interrupts_(check_interrupts),
      temp_schema_(cpp11::as_sexp(cpp11::r_string(NA_STRING))) {
  size_t n = keys.size();
  std::vector<const char*> c_keys(n + 1), c_values(n + 1);

  for (size_t i = 0; i < n; ++i) {
    c_keys[i] = keys[i].c_str();
    c_values[i] = values[i].c_str();
  }
  c_keys[n] = NULL;
  c_values[n] = NULL;

  pConn_ = PQconnectdbParams(&c_keys[0], &c_values[0], false);

  if (PQstatus(pConn_) != CONNECTION_OK) {
    std::string err = PQerrorMessage(pConn_);
    PQfinish(pConn_);
    cpp11::stop("%s", err.c_str());
  }

  PQsetClientEncoding(pConn_, "UTF-8");

  PQsetNoticeProcessor(pConn_, &process_notice, this);
}

DbConnection::~DbConnection() {
  disconnect();
}

void DbConnection::disconnect() {
  try {
    PQfinish(pConn_);
    pConn_ = NULL;
  } catch (...) {}
}

PGconn* DbConnection::conn() {
  return pConn_;
}

void DbConnection::set_current_result(const DbResult* pResult) {
  // same result pointer, nothing to do.
  if (pResult == pCurrentResult_) {
    return;
  }

  // try to clean up remnants of any previous queries.
  // (even if (the new) pResult is NULL, we should try to reset the back-end.)
  // result_create() warns about cancelling the previous query
  // before any C++ work starts.
  if (pCurrentResult_ != NULL) {
    cleanup_query();
  }

  pCurrentResult_ = pResult;
}

void DbConnection::reset_current_result(const DbResult* pResult) {
  // FIXME: inactive result pointer, what to do?
  if (pResult != pCurrentResult_) {
    return;
  }

  cleanup_query();
  pCurrentResult_ = NULL;
}

/**
 * Documentation for canceling queries:
 * https://www.postgresql.org/docs/current/libpq-cancel.html
 **/
void DbConnection::cancel_query() {
  check_connection();

  // first allocate a 'cancel command' data structure.
  // should only return NULL if either:
  //  * the connection is NULL or
  //  * the connection is invalid.
  PGcancel* cancel = PQgetCancel(pConn_);
  if (cancel == NULL) {
    conn_stop("Connection error detected via PQgetCancel()");
  }

  // PQcancel() actually issues the cancel command to the backend.
  char errbuf[256];
  if (!PQcancel(cancel, errbuf, sizeof(errbuf))) {
    defer_warning(errbuf);
  }

  // free up the data structure allocated by PQgetCancel().
  PQfreeCancel(cancel);
}

void DbConnection::finish_query(PGconn* pConn) {
  // Clear pending results
  PGresult* result;
  while ((result = PQgetResult(pConn)) != NULL) {
    PQclear(result);
  }
}

bool DbConnection::is_current_result(const DbResult* pResult) {
  return pCurrentResult_ == pResult;
}

bool DbConnection::has_query() {
  return pCurrentResult_ != NULL;
}

Oid DbConnection::import_lo_from_file(std::string filename, Oid p_oid) {
  Oid lo_oid = lo_import_with_oid(pConn_, filename.c_str(), p_oid);
  if (lo_oid == InvalidOid) {
    cpp11::stop("%s", PQerrorMessage(pConn_));
  }
  return (lo_oid);
}

void DbConnection::export_lo_to_file(Oid p_oid, std::string filename) {
  int result = lo_export(pConn_, p_oid, filename.c_str());
  if (result != 1) {
    cpp11::stop("%s", PQerrorMessage(pConn_));
  }
}

void DbConnection::copy_data(std::string sql, cpp11::list df) {
  R_xlen_t p = df.size();
  if (p == 0) {
    return;
  }

  PGresult* pInit = PQexec(pConn_, sql.c_str());
  if (PQresultStatus(pInit) != PGRES_COPY_IN) {
    // result_stop() takes ownership of `pInit` (extracts fields, clears).
    result_stop(pInit, "Failed to initialise COPY", pConn_, sql.c_str());
  }
  PQclear(pInit);

  std::string buffer;
  int n = Rf_length(df[0]);
  // Sending row at-a-time is faster, presumable because it avoids copies
  // of buffer. Sending data asynchronously appears to be no faster.
  for (int i = 0; i < n; ++i) {
    buffer.clear();
    encode_row_in_buffer(df, i, buffer);

    if (PQputCopyData(pConn_, buffer.data(), static_cast<int>(buffer.size())) !=
        1) {
      conn_stop("Failed to put data");
    }
  }

  if (PQputCopyEnd(pConn_, NULL) != 1) {
    conn_stop("Failed to finish COPY");
  }

  PGresult* pComplete = PQgetResult(pConn_);
  if (PQresultStatus(pComplete) != PGRES_COMMAND_OK) {
    // result_stop() takes ownership of `pComplete` (extracts fields, clears).
    result_stop(pComplete, "COPY returned error", pConn_, sql.c_str());
  }
  PQclear(pComplete);

  finish_query(pConn_);
}

void DbConnection::check_connection() {
  if (!pConn_) {
    cpp11::stop(std::string("Disconnected"));
  }

  ConnStatusType status = PQstatus(pConn_);
  if (status == CONNECTION_OK) {
    return;
  }

  // Status was bad, so try resetting.
  PQreset(pConn_);
  status = PQstatus(pConn_);
  if (status == CONNECTION_OK) {
    return;
  }

  conn_stop("Lost connection to database");
}

cpp11::list DbConnection::info() {
  using namespace cpp11::literals;
  check_connection();

  const char* dbnm = PQdb(pConn_);
  const char* host = PQhost(pConn_);
  const char* port = PQport(pConn_);
  const char* user = PQuser(pConn_);
  int pver = PQprotocolVersion(pConn_);
  int sver = PQserverVersion(pConn_);
  int pid = PQbackendPID(pConn_);
  return cpp11::list(
    { "dbname"_nm = dbnm == NULL ? "" : std::string(dbnm),
      "host"_nm = host == NULL ? "" : std::string(host),
      "port"_nm = port == NULL ? "" : std::string(port),
      "username"_nm = user == NULL ? "" : std::string(user),
      "protocol.version"_nm = pver,
      "server.version"_nm = sver,
      "db.version"_nm = sver,
      "pid"_nm = pid }
  );
}

bool DbConnection::is_check_interrupts() const {
  return check_interrupts_;
}

SEXP DbConnection::quote_string(const cpp11::r_string& x) {
  // Returns a single CHRSXP
  check_connection();

  if (x == NA_STRING) {
    return get_null_string();
  }

  const auto str = static_cast<std::string>(x);
  char* pq_escaped =
    PQescapeLiteral(pConn_, str.c_str(), static_cast<size_t>(-1));
  auto escaped = Rf_mkCharCE(pq_escaped, CE_UTF8);
  PQfreemem(pq_escaped);

  return escaped;
}

SEXP DbConnection::quote_identifier(const cpp11::r_string& x) {
  // Returns a single CHRSXP
  check_connection();

  const auto str = static_cast<std::string>(x);
  char* pq_escaped =
    PQescapeIdentifier(pConn_, str.c_str(), static_cast<size_t>(-1));
  auto escaped = Rf_mkCharCE(pq_escaped, CE_UTF8);
  PQfreemem(pq_escaped);

  return escaped;
}

SEXP DbConnection::get_null_string() {
  static cpp11::sexp null = Rf_mkCharCE("NULL", CE_UTF8);
  return null;
}

bool DbConnection::is_transacting() const {
  return transacting_;
}

void DbConnection::set_transacting(bool transacting) {
  transacting_ = transacting;
}

cpp11::strings DbConnection::get_temp_schema() const {
  return temp_schema_;
}

void DbConnection::set_temp_schema(cpp11::strings temp_schema) {
  temp_schema_ = temp_schema;
}

void DbConnection::conn_stop(const char* msg) {
  conn_stop(conn(), msg);
}

void DbConnection::conn_stop(PGconn* conn, const char* msg) {
  // No result available: raise a classed condition without SQLSTATE/fields.
  result_stop(NULL, msg, conn);
}

void DbConnection::result_stop(
  PGresult* res,
  const char* msg,
  PGconn* conn,
  const char* statement
) {
  // Copied first, before any R code runs.
  const bool has_statement = statement != NULL;
  const std::string stmt = has_statement ? statement : "";
  const std::string step = msg;

  // The full libpq message, kept for errors that the server did not report.
  // A server error always carries a SQLSTATE; its text arrives in the client
  // encoding, which RPostgres sets to UTF-8. A message that libpq produces
  // itself, such as for a lost connection, is in the native encoding of the
  // R process, also when libpq wraps it in a result.
  const char* res_msg = res ? PQresultErrorMessage(res) : NULL;
  const bool from_server = res && PQresultErrorField(res, PG_DIAG_SQLSTATE);
  // Without a result or a connection, the message is the step alone.
  std::string full = std::string(msg);
  if (res || conn) {
    full += " : ";
    full += res_msg && *res_msg ? res_msg : PQerrorMessage(conn);
  }

  // Copy the libpq diagnostic fields into C++ strings and release `res`
  // before allocating any R object, so that an R error during allocation
  // cannot leak it.
  static const struct {
    const char* name;
    int code;
  } diag[] = {
    { "sqlstate", PG_DIAG_SQLSTATE },
    { "primary", PG_DIAG_MESSAGE_PRIMARY },
    { "position", PG_DIAG_STATEMENT_POSITION },
    { "hint", PG_DIAG_MESSAGE_HINT },
    { "detail", PG_DIAG_MESSAGE_DETAIL },
    { "context", PG_DIAG_CONTEXT },
    { "internal_query", PG_DIAG_INTERNAL_QUERY },
    { "internal_position", PG_DIAG_INTERNAL_POSITION },
    { "table", PG_DIAG_TABLE_NAME },
    { "column", PG_DIAG_COLUMN_NAME },
    { "datatype", PG_DIAG_DATATYPE_NAME },
    { "constraint", PG_DIAG_CONSTRAINT_NAME },
    { "schema", PG_DIAG_SCHEMA_NAME },
  };
  const size_t n_diag = sizeof(diag) / sizeof(diag[0]);
  std::vector<std::pair<bool, std::string> > values;
  for (size_t i = 0; i < n_diag; ++i) {
    const char* v = res ? PQresultErrorField(res, diag[i].code) : NULL;
    values.push_back(std::make_pair(v != NULL, v ? std::string(v) : ""));
  }

  // We own `res`: clear it now that all fields have been copied out.
  if (res) {
    PQclear(res);
  }

  // Warnings queued during this call, such as a failed PQcancel()
  // while cleaning up the previous query, travel with the error,
  // because the entry point never reaches its own raise_deferred_warnings().
  const std::vector<std::string> warnings = take_deferred_warnings();

  // Absent fields are stored as NULL so the R side sees a stable set of names.
  cpp11::writable::list fields(static_cast<R_xlen_t>(n_diag));
  cpp11::writable::strings names(static_cast<R_xlen_t>(n_diag));
  for (size_t i = 0; i < n_diag; ++i) {
    if (values[i].first) {
      fields[i] = cpp11::as_sexp(values[i].second);
    }
    names[i] = diag[i].name;
  }
  fields.names() = names;

  cpp11::sexp message_char =
    cpp11::safe[Rf_mkCharCE](full.c_str(), from_server ? CE_UTF8 : CE_NATIVE);
  cpp11::sexp message = cpp11::safe[Rf_ScalarString](message_char);

  cpp11::sexp statement_sexp = R_NilValue;
  if (has_statement) {
    cpp11::sexp statement_char =
      cpp11::safe[Rf_mkCharCE](stmt.c_str(), CE_UTF8);
    statement_sexp = cpp11::safe[Rf_ScalarString](statement_char);
  }

  cpp11::writable::strings warnings_sexp(
    static_cast<R_xlen_t>(warnings.size())
  );
  for (size_t i = 0; i < warnings.size(); ++i) {
    warnings_sexp[i] =
      cpp11::r_string(cpp11::safe[Rf_mkCharCE](warnings[i].c_str(), CE_NATIVE));
  }

  // Looked up on every call rather than cached in a static,
  // so that a reloaded namespace is honored; this only runs on errors.
  cpp11::function signal_pq_error =
    cpp11::package("RPostgres")["signal_pq_error"];
  signal_pq_error(step.c_str(), message, fields, statement_sexp, warnings_sexp);

  // signal_pq_error() always calls stop(); this is an unreachable fallback.
  cpp11::stop("%s", full.c_str());  // # nocov
}

void DbConnection::cleanup_query() {
  if (!pConn_) {
    return;
  }

  if (pCurrentResult_ != NULL && !(pCurrentResult_->complete())) {
    cancel_query();
  }
  finish_query(pConn_);
}

cpp11::list DbConnection::wait_for_notify(int timeout_secs) {
  using namespace cpp11::literals;
  PGnotify* notify;
  cpp11::writable::list out;
  int socket = -1;
  fd_set input;

  while (TRUE) {
    // See if there's a notification waiting, if so return it
    if (!PQconsumeInput(pConn_)) {
      conn_stop("Failed to consume input from the server");
    }
    if ((notify = PQnotifies(pConn_)) != NULL) {
      out = cpp11::list(
        { "channel"_nm = cpp11::writable::strings({ notify->relname }),
          "pid"_nm = cpp11::writable::integers({ notify->be_pid }),
          "payload"_nm = cpp11::writable::strings({ notify->extra }) }
      );
      PQfreemem(notify);
      return out;
    }

    if (socket != -1) {
      // Socket open, so already been round once, give up.
      return cpp11::list();
    }

    // Open DB socket and wait for new data for at most (timeout_secs) seconds
    if ((socket = PQsocket(pConn_)) < 0) {
      conn_stop("Failed to get connection socket");
    }
    FD_ZERO(&input);
    FD_SET(socket, &input);
    timeval timeout = { 0, 0 };
    timeout.tv_sec = timeout_secs;
    if (select(socket + 1, &input, NULL, NULL, &timeout) < 0) {
      // Not a libpq error: no libpq text.
      result_stop(NULL, "select() on the connection failed", NULL);
    }
  }
}

void DbConnection::process_notice(void* /*This*/, const char* message) {
  cpp11::message(message);
}

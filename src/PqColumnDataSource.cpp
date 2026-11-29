#include "pch.h"
#include <boost/lexical_cast.hpp>
#include "PqColumnDataSource.h"
#include "PqResultSource.h"
#include "PqUtils.h"

// Parsers for the text output of PostgreSQL's date and time types
// with DateStyle ISO.
// Each takes the current position and the end of the value,
// never reads at or past the end,
// and advances the position only on success.
namespace {

bool is_digit(char c) {
  return c >= '0' && c <= '9';
}

bool parse_char(const char*& val, const char* end, char c) {
  if (val == end || *val != c) {
    return false;
  }
  ++val;
  return true;
}

// One to max_digits decimal digits
bool parse_uint(const char*& val, const char* end, int max_digits, int& out) {
  const char* p = val;
  int ret = 0;
  for (; p != end && p - val < max_digits && is_digit(*p); ++p) {
    ret = ret * 10 + (*p - '0');
  }
  if (p == val) {
    return false;
  }
  out = ret;
  val = p;
  return true;
}

// YYYY-MM-DD, PostgreSQL emits four or more digits for the year
bool parse_ymd(const char*& val, const char* end, int& y, int& m, int& d) {
  const char* p = val;
  // Up to 5874897, the largest year of the date type;
  // days_from_civil() overflows int for larger years
  if (!parse_uint(p, end, 7, y) || y > 5874897 || !parse_char(p, end, '-') ||
      !parse_uint(p, end, 2, m) || !parse_char(p, end, '-') ||
      !parse_uint(p, end, 2, d)) {
    return false;
  }
  val = p;
  return true;
}

// The " BC" suffix of years before 1 AD, after any offset from UTC
bool parse_bc(const char*& val, const char* end) {
  if (end - val < 3 || strncmp(val, " BC", 3) != 0) {
    return false;
  }
  val += 3;
  return true;
}

// The whole value is "infinity" or "-infinity"
bool parse_infinity(const char* val, const char* end, double& out) {
  const size_t len = static_cast<size_t>(end - val);
  if (len == 8 && strncmp(val, "infinity", 8) == 0) {
    out = R_PosInf;
    return true;
  }
  if (len == 9 && strncmp(val, "-infinity", 9) == 0) {
    out = R_NegInf;
    return true;
  }
  return false;
}

}  // namespace

PqColumnDataSource::PqColumnDataSource(
  PqResultSource* result_source_,
  const DATA_TYPE dt_,
  const int j
)
    : DbColumnDataSource(j), result_source(result_source_), dt(dt_) {}

PqColumnDataSource::~PqColumnDataSource() {}

DATA_TYPE PqColumnDataSource::get_data_type() const {
  return dt;
}

DATA_TYPE PqColumnDataSource::get_decl_data_type() const {
  return dt;
}

bool PqColumnDataSource::is_null() const {
  return PQgetisnull(get_result(), get_row(), get_j()) != 0;
}

int PqColumnDataSource::fetch_bool() const {
  return (strcmp(get_result_value(), "t") == 0);
}

int PqColumnDataSource::fetch_int() const {
  return atoi(get_result_value());
}

int64_t PqColumnDataSource::fetch_int64() const {
  return boost::lexical_cast<int64_t>(get_result_value());
}

double PqColumnDataSource::fetch_real() const {
  const char* value = get_result_value();

  if (strcmp(value, "-Infinity") == 0) {
    return -INFINITY;
  } else if (strcmp(value, "Infinity") == 0) {
    return INFINITY;
  } else if (strcmp(value, "NaN") == 0) {
    return NAN;
  } else {
    return atof(value);
  }
}

SEXP PqColumnDataSource::fetch_string() const {
  return Rf_mkCharCE(get_result_value(), CE_UTF8);
}

SEXP PqColumnDataSource::fetch_blob() const {
  const void* val = get_result_value();

  size_t to_length = 0;
  unsigned char* unescaped_blob =
    PQunescapeBytea(static_cast<const unsigned char*>(val), &to_length);

  SEXP bytes = Rf_allocVector(RAWSXP, static_cast<R_xlen_t>(to_length));
  memcpy(RAW(bytes), unescaped_blob, to_length);

  PQfreemem(unescaped_blob);

  return bytes;
}

double PqColumnDataSource::fetch_date() const {
  const char* val = get_result_value();
  const char* end = val + strlen(val);

  double special;
  if (parse_infinity(val, end, special)) {
    return special;
  }

  int year, mon, mday;
  if (!parse_ymd(val, end, year, mon, mday)) {
    return NA_REAL;
  }
  bool bc = parse_bc(val, end);
  if (val != end) {
    return NA_REAL;
  }
  if (bc) {
    year = 1 - year;
  }
  return days_from_civil(year, mon, mday);
}

double PqColumnDataSource::fetch_datetime_local() const {
  return convert_datetime(get_result_value());
}

double PqColumnDataSource::fetch_datetime() const {
  return convert_datetime(get_result_value());
}

double PqColumnDataSource::fetch_time() const {
  const char* val = get_result_value();
  int hour = (*val - 0x30) * 10;
  hour += (*(++val) - 0x30);
  val++;
  int min = (*(++val) - 0x30) * 10;
  min += (*(++val) - 0x30);
  val++;
  double sec = strtod(++val, NULL);
  return static_cast<double>(hour * 3600 + min * 60) + sec;
}

double PqColumnDataSource::convert_datetime(const char* val) {
  const char* end = val + strlen(val);

  double special;
  if (parse_infinity(val, end, special)) {
    return special;
  }

  int year, mon, mday, hour, min, sec;
  if (!parse_ymd(val, end, year, mon, mday) || !parse_char(val, end, ' ') ||
      !parse_uint(val, end, 2, hour) || !parse_char(val, end, ':') ||
      !parse_uint(val, end, 2, min) || !parse_char(val, end, ':') ||
      !parse_uint(val, end, 2, sec)) {
    return NA_REAL;
  }

  // Fractional seconds, PostgreSQL emits at most six digits
  double frac = 0;
  if (parse_char(val, end, '.')) {
    long long num = 0, den = 1;
    if (val == end || !is_digit(*val)) {
      return NA_REAL;
    }
    for (; val != end && is_digit(*val); ++val) {
      if (den < 1000000000000000LL) {
        num = num * 10 + (*val - '0');
        den *= 10;
      }
    }
    frac = static_cast<double>(num) / static_cast<double>(den);
  }

  // Offset from UTC: +HH, +HH:MM, or +HH:MM:SS (local mean time)
  int utcoffset = 0;
  if (val != end && (*val == '+' || *val == '-')) {
    int sign = (*val++ == '+' ? +1 : -1);
    int tz_hours = 0, tz_minutes = 0, tz_seconds = 0;
    if (!parse_uint(val, end, 2, tz_hours)) {
      return NA_REAL;
    }
    if (parse_char(val, end, ':')) {
      if (!parse_uint(val, end, 2, tz_minutes)) {
        return NA_REAL;
      }
      if (parse_char(val, end, ':') && !parse_uint(val, end, 2, tz_seconds)) {
        return NA_REAL;
      }
    }
    utcoffset = sign * (tz_hours * 3600 + tz_minutes * 60 + tz_seconds);
  }

  bool bc = parse_bc(val, end);
  if (val != end) {
    return NA_REAL;
  }
  if (bc) {
    year = 1 - year;
  }

  // Exact in double: the largest value is far below 2^53
  double days = days_from_civil(year, mon, mday);
  double secs = days * 86400 + hour * 3600 + min * 60 + sec;

  return secs + frac - utcoffset;
}

const PGresult* PqColumnDataSource::get_result() const {
  return result_source->get_result();
}

int PqColumnDataSource::get_row() const {
  return result_source->get_row();
}

const char* PqColumnDataSource::get_result_value() const {
  const char* val = PQgetvalue(get_result(), get_row(), get_j());
  return val;
}

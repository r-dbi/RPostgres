#include "pch.h"
#include <boost/lexical_cast.hpp>
#include <sstream>
#include "PqColumnDataSource.h"
#include "PqResultSource.h"
#include "PqUtils.h"

PqColumnDataSource::PqColumnDataSource(
  PqResultSource* result_source_,
  const DATA_TYPE dt_,
  const int j
)
    : DbColumnDataSource(j),
      result_source(result_source_),
      dt(dt_),
      n_parse_failures(0) {}

PqColumnDataSource::~PqColumnDataSource() {}

DATA_TYPE PqColumnDataSource::get_data_type() const {
  return dt;
}

DATA_TYPE PqColumnDataSource::get_decl_data_type() const {
  return dt;
}

bool PqColumnDataSource::is_null() const {
  return PQgetisnull(get_result(), 0, get_j()) != 0;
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

namespace {

inline bool is_digit(char c) {
  return c >= '0' && c <= '9';
}

// Parses the text output of a money value.
// Its format depends on the server's lc_monetary setting,
// as in "$1,234.56", "-1.234,56 \u20ac", "CHF- 1\u2019234.50", "($1.00)",
// or "1,234.500-" after an Arabic currency symbol that contains dots.
// Everything before the first digit and after the last one
// is the currency symbol and the sign.
// Between them, PostgreSQL's cash_out() writes digit groups
// joined by a thousands separator of any length,
// and, unless the locale has no fractional digits,
// a single-byte decimal separator before the last group.
// Returns false if the text cannot be parsed unambiguously.
// With a single single-byte separator followed by three or four digits,
// "1,234" is 1234 in ja_JP (no fractional digits)
// and 1.234 in sq_AL (three fractional digits).
bool parse_money(const char* value, double* out) {
  const char* begin = value;
  while (*begin != '\0' && !is_digit(*begin)) {
    ++begin;
  }
  if (*begin == '\0') {
    return false;
  }
  const char* end = value + strlen(value);
  while (!is_digit(end[-1])) {
    --end;
  }

  // The sign sits outside the digits, possibly next to the currency symbol:
  // a minus sign, or parentheses around the amount.
  // An ASCII '-' and '(' cover every glibc locale:
  // all their negative_sign values are "-" or empty (then cash_out() uses "-"),
  // n_sign_posn 0 means parentheses,
  // and no currency_symbol contains '-', '(' or ')'.
  bool negative = false;
  bool open_paren = false;
  for (const char* p = value; p < begin; ++p) {
    if (*p == '-') {
      negative = true;
    }
    if (*p == '(') {
      open_paren = true;
    }
  }
  for (const char* p = end; *p != '\0'; ++p) {
    if (*p == '-') {
      negative = true;
    }
    if (*p == ')' && open_paren) {
      negative = true;
    }
  }

  // Split into digit groups and the separators between them.
  std::vector<std::string> groups;
  std::vector<std::string> seps;
  for (const char* p = begin; p < end;) {
    const char* q = p;
    while (q < end && is_digit(*q)) {
      ++q;
    }
    groups.push_back(std::string(p, q));
    if (q == end) {
      break;
    }
    p = q;
    while (p < end && !is_digit(*p)) {
      ++p;
    }
    seps.push_back(std::string(q, p));
  }

  // The number of leading separators that are thousands separators.
  const size_t n_seps = seps.size();
  size_t n_thousands;
  if (n_seps == 0) {
    n_thousands = 0;
  } else if (n_seps >= 2 && seps[n_seps - 1] != seps[n_seps - 2]) {
    // Two kinds of separators: the last one is the decimal separator.
    if (seps[n_seps - 1].size() != 1) {
      return false;
    }
    n_thousands = n_seps - 1;
  } else if (n_seps >= 2) {
    // The same separator repeated: thousands separators only.
    n_thousands = n_seps;
  } else if (seps[0].size() != 1) {
    // The decimal separator is a single byte, this one is not.
    n_thousands = 1;
  } else if (groups[0][0] == '0') {
    // A leading group of thousands never starts with a zero.
    n_thousands = 0;
  } else if (groups[1].size() == 3 || groups[1].size() == 4) {
    // Either a group of thousands or the fractional digits.
    // This loses amounts from 1,000 to 999,999 in locales
    // without fractional digits (ja_JP, ko_KR, is_IS, vi_VN, ...),
    // and amounts from 1 to 999.999 in locales with three (ar_KW, ...).
    return false;
  } else {
    n_thousands = 0;
  }

  // Thousands separators are all the same, between groups of the same size.
  // The leading group is no larger and has no leading zero.
  if (n_thousands > 0) {
    const size_t group_size = groups[1].size();
    if (groups[0].size() > group_size || groups[0][0] == '0') {
      return false;
    }
    for (size_t i = 1; i <= n_thousands; ++i) {
      if (seps[i - 1] != seps[0]) {
        return false;
      }
      if (groups[i].size() != group_size) {
        return false;
      }
    }
  }

  std::string number = negative ? "-" : "";
  for (size_t i = 0; i < groups.size(); ++i) {
    if (i > n_thousands) {
      number += '.';
    }
    number += groups[i];
  }

  *out = strtod(number.c_str(), NULL);
  return true;
}

}  // namespace

double PqColumnDataSource::fetch_real() const {
  const char* value = get_result_value();

  if (strcmp(value, "-Infinity") == 0) {
    return -INFINITY;
  } else if (strcmp(value, "Infinity") == 0) {
    return INFINITY;
  } else if (strcmp(value, "NaN") == 0) {
    return NAN;
  }

  // numeric, float4 and float8 values are plain numbers.
  char* end;
  double ret = strtod(value, &end);
  if (end != value && *end == '\0') {
    return ret;
  }

  // money values carry a currency symbol and separators.
  if (parse_money(value, &ret)) {
    return ret;
  }

  // Warn once per column and fetch, in warn_parse_failures().
  // Each fetch builds fresh column sources, so the count starts at zero.
  if (n_parse_failures == 0) {
    first_parse_failure = value;
  }
  ++n_parse_failures;
  return NA_REAL;
}

void PqColumnDataSource::warn_parse_failures(const std::string& name) const {
  if (n_parse_failures == 0) {
    return;
  }

  std::stringstream ss;
  ss << "Column `" << name << "`: can't parse " << n_parse_failures
     << " value(s) unambiguously as numbers, returning NA, such as \""
     << first_parse_failure << "\". "
     << "For money columns, the format depends on lc_monetary, "
     << "cast them to numeric in the query.";

  // Not a format string: the name and the value may contain '%'.
  cpp11::warning("%s", ss.str().c_str());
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
  int year = *val - 0x30;
  year *= 10;
  year += (*(++val) - 0x30);
  year *= 10;
  year += (*(++val) - 0x30);
  year *= 10;
  year += (*(++val) - 0x30);
  val++;
  int mon = 10 * (*(++val) - 0x30);
  mon += (*(++val) - 0x30);
  val++;
  int mday = (*(++val) - 0x30) * 10;
  mday += (*(++val) - 0x30);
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
  struct tm date;
  date.tm_isdst = -1;
  date.tm_year = *val++ - 0x30;
  date.tm_year *= 10;
  date.tm_year += (*val++ - 0x30);
  date.tm_year *= 10;
  date.tm_year += (*val++ - 0x30);
  date.tm_year *= 10;
  date.tm_year += (*val++ - 0x30) - 1900;

  val++;
  date.tm_mon = (*val++ - 0x30) * 10;
  date.tm_mon += (*val++ - 0x30) - 1;

  val++;
  date.tm_mday = (*val++ - 0x30) * 10;
  date.tm_mday += (*val++ - 0x30);

  val++;
  date.tm_hour = (*val++ - 0x30) * 10;
  date.tm_hour += (*val++ - 0x30);

  val++;
  date.tm_min = (*val++ - 0x30) * 10;
  date.tm_min += (*val++ - 0x30);

  val++;
  char* end;
  double sec = strtod(val, &end);
  val = end;

  date.tm_sec = static_cast<int>(sec);

  int utcoffset = 0;
  if (*val == '+' || *val == '-') {
    int tz_hours = 0, tz_minutes = 0, sign = 0;
    sign = (*val++ == '+' ? +1 : -1);

    tz_hours = (*val++ - 0x30) * 10;
    tz_hours += (*val++ - 0x30);

    if (*val == ':') {
      ++val;
      tz_minutes = (*val++ - 0x30) * 10;
      tz_minutes += (*val++ - 0x30);
    }

    utcoffset = sign * (tz_hours * 3600 + tz_minutes * 60);
  }

  time_t time = tm_to_time_t(date);

  double ret = static_cast<double>(time) + (sec - date.tm_sec) - utcoffset;

  return ret;
}

PGresult* PqColumnDataSource::get_result() const {
  return result_source->get_result();
}

const char* PqColumnDataSource::get_result_value() const {
  const char* val = PQgetvalue(get_result(), 0, get_j());
  return val;
}

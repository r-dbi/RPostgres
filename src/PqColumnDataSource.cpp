#include "pch.h"
#include <boost/lexical_cast.hpp>
#include "PqColumnDataSource.h"
#include "PqResultSource.h"
#include "PqUtils.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>

// Prototype: binary result format ////////////////////////////////////////////
//
// Layouts follow PostgreSQL's *_send() functions, all in network byte order.

namespace {

inline uint16_t read_u16(const char* p) {
  const unsigned char* u = reinterpret_cast<const unsigned char*>(p);
  return static_cast<uint16_t>((u[0] << 8) | u[1]);
}

inline uint32_t read_u32(const char* p) {
  const unsigned char* u = reinterpret_cast<const unsigned char*>(p);
  return (static_cast<uint32_t>(u[0]) << 24) |
         (static_cast<uint32_t>(u[1]) << 16) |
         (static_cast<uint32_t>(u[2]) << 8) | static_cast<uint32_t>(u[3]);
}

inline uint64_t read_u64(const char* p) {
  return (static_cast<uint64_t>(read_u32(p)) << 32) | read_u32(p + 4);
}

// Days and seconds between 1970-01-01 and 2000-01-01
const int POSTGRES_EPOCH_DAYS = 10957;
const int64_t POSTGRES_EPOCH_SECS = 946684800;
const int64_t USECS_PER_SEC = 1000000;

// Floor division and modulo for possibly negative values
inline int64_t floor_div(int64_t a, int64_t b) {
  int64_t q = a / b;
  if ((a % b != 0) && ((a < 0) != (b < 0))) {
    --q;
  }
  return q;
}

inline int64_t floor_mod(int64_t a, int64_t b) {
  return a - floor_div(a, b) * b;
}

const uint16_t NUMERIC_POS = 0x0000;
const uint16_t NUMERIC_NEG = 0x4000;
const uint16_t NUMERIC_NAN = 0xC000;
const uint16_t NUMERIC_PINF = 0xD000;
const uint16_t NUMERIC_NINF = 0xF000;

bool numeric_direct_from_env() {
  const char* env = getenv("RPOSTGRES_NUMERIC_DECODE");
  return env != NULL && strcmp(env, "direct") == 0;
}

}  // namespace

PqColumnDataSource::PqColumnDataSource(
  PqResultSource* result_source_,
  const DATA_TYPE dt_,
  const int j
)
    : DbColumnDataSource(j),
      result_source(result_source_),
      dt(dt_),
      numeric_direct(numeric_direct_from_env()) {}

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
  if (is_binary()) {
    return get_result_value()[0] != 0;
  }
  return (strcmp(get_result_value(), "t") == 0);
}

int PqColumnDataSource::fetch_int() const {
  if (is_binary()) {
    const char* val = get_result_value();
    switch (get_oid()) {
    case 21:  // int2
      return static_cast<int16_t>(read_u16(val));
    case 23:  // int4
      return static_cast<int32_t>(read_u32(val));
    case 26:  // oid: wraps like atoi() on the text form with glibc
      return static_cast<int>(read_u32(val));
    default:
      cpp11::stop("Unexpected OID %d for binary integer", (int)get_oid());
    }
  }
  return atoi(get_result_value());
}

int64_t PqColumnDataSource::fetch_int64() const {
  if (is_binary()) {
    return static_cast<int64_t>(read_u64(get_result_value()));
  }
  return boost::lexical_cast<int64_t>(get_result_value());
}

double PqColumnDataSource::fetch_real() const {
  const char* value = get_result_value();

  if (is_binary()) {
    switch (get_oid()) {
    case 700:
      {  // float4
        uint32_t bits = read_u32(value);
        float f;
        memcpy(&f, &bits, sizeof(f));
        return static_cast<double>(f);
      }
    case 701:
      {  // float8
        uint64_t bits = read_u64(value);
        double d;
        memcpy(&d, &bits, sizeof(d));
        return d;
      }
    case 1700:  // numeric
      if (numeric_direct) {
        return convert_numeric_binary_direct(value, get_result_length());
      }
      return convert_numeric_binary(value, get_result_length());
    default:
      cpp11::stop("Unexpected OID %d for binary real", (int)get_oid());
    }
  }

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
  if (is_binary()) {
    const char* val = get_result_value();
    int len = get_result_length();
    switch (get_oid()) {
    case 18:
      {  // "char": replicate charout()
        unsigned char ch = static_cast<unsigned char>(val[0]);
        char buf[5];
        if (ch & 0x80) {
          buf[0] = '\\';
          buf[1] = static_cast<char>('0' + (ch >> 6));
          buf[2] = static_cast<char>('0' + ((ch >> 3) & 7));
          buf[3] = static_cast<char>('0' + (ch & 7));
          buf[4] = '\0';
        } else {
          // A zero byte gives the empty string, as in charout()
          buf[0] = static_cast<char>(ch);
          buf[1] = '\0';
        }
        return Rf_mkCharCE(buf, CE_UTF8);
      }
    case 2950:
      {  // uuid
        const unsigned char* u = reinterpret_cast<const unsigned char*>(val);
        static const char hex[] = "0123456789abcdef";
        char buf[37];
        char* out = buf;
        for (int k = 0; k < 16; ++k) {
          if (k == 4 || k == 6 || k == 8 || k == 10) {
            *out++ = '-';
          }
          *out++ = hex[u[k] >> 4];
          *out++ = hex[u[k] & 0x0f];
        }
        *out = '\0';
        return Rf_mkCharCE(buf, CE_UTF8);
      }
    case 3802:  // jsonb: version byte, then text
      if (len < 1 || val[0] != 1) {
        cpp11::stop("Unsupported jsonb binary version");
      }
      return Rf_mkCharLenCE(val + 1, len - 1, CE_UTF8);
    default:  // text, varchar, bpchar, name, unknown, json
      return Rf_mkCharLenCE(val, len, CE_UTF8);
    }
  }
  return Rf_mkCharCE(get_result_value(), CE_UTF8);
}

SEXP PqColumnDataSource::fetch_blob() const {
  if (is_binary()) {
    // bytea and void: raw bytes, no unescaping
    int len = get_result_length();
    SEXP bytes = Rf_allocVector(RAWSXP, static_cast<R_xlen_t>(len));
    if (len > 0) {
      memcpy(RAW(bytes), get_result_value(), len);
    }
    return bytes;
  }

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
  if (is_binary()) {
    int32_t days = static_cast<int32_t>(read_u32(val));
    if (days == INT32_MAX) {
      return R_PosInf;
    }
    if (days == INT32_MIN) {
      return R_NegInf;
    }
    return static_cast<double>(days) + POSTGRES_EPOCH_DAYS;
  }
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
  if (is_binary()) {
    int64_t usecs = static_cast<int64_t>(read_u64(get_result_value()));
    if (usecs == INT64_MAX) {
      return R_PosInf;
    }
    if (usecs == INT64_MIN) {
      return R_NegInf;
    }
    return convert_datetime_binary(usecs);
  }
  return convert_datetime(get_result_value());
}

double PqColumnDataSource::fetch_datetime() const {
  if (is_binary()) {
    int64_t usecs = static_cast<int64_t>(read_u64(get_result_value()));
    if (usecs == INT64_MAX) {
      return R_PosInf;
    }
    if (usecs == INT64_MIN) {
      return R_NegInf;
    }
    return convert_datetime_binary(usecs);
  }
  return convert_datetime(get_result_value());
}

double PqColumnDataSource::fetch_time() const {
  const char* val = get_result_value();
  if (is_binary()) {
    // time and timetz: int64 microseconds; the timetz zone (int32) is dropped
    return convert_time_binary(static_cast<int64_t>(read_u64(val)));
  }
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

// Same arithmetic as fetch_time() on the text form:
// whole seconds of the day as double plus the seconds as strtod() parses them
// (an exact integer divided by 1e6 is correctly rounded, like strtod()).
double PqColumnDataSource::convert_time_binary(int64_t usecs) {
  int64_t secs = floor_div(usecs, USECS_PER_SEC);
  int64_t frac = usecs - secs * USECS_PER_SEC;
  int64_t s = secs % 60;
  int64_t hm = secs - s;
  double sec = static_cast<double>(s * USECS_PER_SEC + frac) / 1e6;
  return static_cast<double>(hm) + sec;
}

// Same arithmetic as convert_datetime() on the text form with a zero UTC offset
double PqColumnDataSource::convert_datetime_binary(int64_t usecs) {
  int64_t secs = floor_div(usecs, USECS_PER_SEC);
  int64_t frac = usecs - secs * USECS_PER_SEC;
  int64_t unix_secs = secs + POSTGRES_EPOCH_SECS;
  int64_t s = floor_mod(unix_secs, 60);
  double sec = static_cast<double>(s * USECS_PER_SEC + frac) / 1e6;
  return static_cast<double>(unix_secs) + (sec - static_cast<double>(s));
}

// numeric_send(): int16 ndigits, int16 weight, uint16 sign, int16 dscale,
// then ndigits base-10000 digits (int16).
// Builds an exact decimal string and parses it with strtod(),
// which is correctly rounded, like atof() on the text form.
double PqColumnDataSource::convert_numeric_binary(const char* val, int len) {
  if (len < 8) {
    cpp11::stop("Invalid binary numeric");
  }
  int ndigits = static_cast<int16_t>(read_u16(val));
  int weight = static_cast<int16_t>(read_u16(val + 2));
  uint16_t sign = read_u16(val + 4);
  int dscale = static_cast<int16_t>(read_u16(val + 6));

  if (sign == NUMERIC_NAN) {
    return R_NaN;
  }
  if (sign == NUMERIC_PINF) {
    return R_PosInf;
  }
  if (sign == NUMERIC_NINF) {
    return R_NegInf;
  }
  if (sign != NUMERIC_POS && sign != NUMERIC_NEG) {
    cpp11::stop("Invalid binary numeric sign");
  }
  if (len < 8 + 2 * ndigits) {
    cpp11::stop("Invalid binary numeric length");
  }
  if (ndigits == 0) {
    return 0.0;
  }

  // Decimal exponent of the last digit;
  // drop digits beyond dscale as numeric_out() would
  int exponent = 4 * (weight - ndigits + 1);
  int cut = 0;
  if (exponent < 0 && -exponent > dscale) {
    cut = -exponent - dscale;
    exponent += cut;
  }

  // Sign, 4 * ndigits digits, "e", exponent, NUL
  std::vector<char> heap;
  char stack[256];
  size_t size = 4 * static_cast<size_t>(ndigits) + 16;
  char* str = stack;
  if (size > sizeof(stack)) {
    heap.resize(size);
    str = &heap[0];
  }

  char* out = str;
  if (sign == NUMERIC_NEG) {
    *out++ = '-';
  }
  char* digits = out;
  for (int i = 0; i < ndigits; ++i) {
    int d = static_cast<int16_t>(read_u16(val + 8 + 2 * i));
    out[3] = static_cast<char>('0' + d % 10);
    d /= 10;
    out[2] = static_cast<char>('0' + d % 10);
    d /= 10;
    out[1] = static_cast<char>('0' + d % 10);
    d /= 10;
    out[0] = static_cast<char>('0' + d);
    out += 4;
  }
  out -= cut;
  if (out <= digits) {
    return 0.0;
  }

  *out++ = 'e';
  if (exponent < 0) {
    *out++ = '-';
    exponent = -exponent;
  }
  char exp_buf[16];
  int n_exp = 0;
  do {
    exp_buf[n_exp++] = static_cast<char>('0' + exponent % 10);
    exponent /= 10;
  } while (exponent > 0);
  while (n_exp > 0) {
    *out++ = exp_buf[--n_exp];
  }
  *out = '\0';

  return strtod(str, NULL);
}

// Experimental: accumulate the base-10000 digits in a double
// and scale by a power of ten.
// Not correctly rounded in general; compared against strtod() in bench/.
double PqColumnDataSource::convert_numeric_binary_direct(
  const char* val,
  int len
) {
  if (len < 8) {
    cpp11::stop("Invalid binary numeric");
  }
  int ndigits = static_cast<int16_t>(read_u16(val));
  int weight = static_cast<int16_t>(read_u16(val + 2));
  uint16_t sign = read_u16(val + 4);

  if (sign == NUMERIC_NAN) {
    return R_NaN;
  }
  if (sign == NUMERIC_PINF) {
    return R_PosInf;
  }
  if (sign == NUMERIC_NINF) {
    return R_NegInf;
  }
  if (len < 8 + 2 * ndigits) {
    cpp11::stop("Invalid binary numeric length");
  }

  double acc = 0;
  for (int i = 0; i < ndigits; ++i) {
    acc = acc * 10000 + static_cast<int16_t>(read_u16(val + 8 + 2 * i));
  }
  int exponent = 4 * (weight - ndigits + 1);
  static const double pow10[] = { 1e0,  1e1,  1e2,  1e3,  1e4,  1e5,
                                  1e6,  1e7,  1e8,  1e9,  1e10, 1e11,
                                  1e12, 1e13, 1e14, 1e15, 1e16, 1e17,
                                  1e18, 1e19, 1e20, 1e21, 1e22 };
  if (exponent >= 0) {
    acc *= (exponent <= 22) ? pow10[exponent] : pow(10.0, exponent);
  } else {
    acc /= (-exponent <= 22) ? pow10[-exponent] : pow(10.0, -exponent);
  }
  return sign == NUMERIC_NEG ? -acc : acc;
}

bool PqColumnDataSource::is_binary() const {
  return PQfformat(get_result(), get_j()) == 1;
}

Oid PqColumnDataSource::get_oid() const {
  return PQftype(get_result(), get_j());
}

int PqColumnDataSource::get_result_length() const {
  return PQgetlength(get_result(), 0, get_j());
}

PGresult* PqColumnDataSource::get_result() const {
  return result_source->get_result();
}

const char* PqColumnDataSource::get_result_value() const {
  const char* val = PQgetvalue(get_result(), 0, get_j());
  return val;
}

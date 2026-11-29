# Binary result transport

Status: design, not implemented.
Scope: the format in which libpq delivers query results to RPostgres, from `dbSendQuery()` to the values the column sources decode.
Parameters, `COPY`, and the R-side type mapping are out of scope except where noted.

## Goal

Request query results from the server in PostgreSQL's binary format instead of text,
following the discussion of `money` in #659.
Binary values have a fixed, locale-independent layout, defined by each type's `*_send()` function in the server.
They avoid formatting on the server and parsing on the client, and they are immune to `DateStyle`, `lc_monetary`, and `extra_float_digits`.

## What libpq allows

- The format is chosen per execution, not per column:
  `PQsendQueryParams()` and `PQsendQueryPrepared()` take one `resultFormat` flag (0 text, 1 binary) for all columns.
  The wire protocol's `Bind` message can carry a format per column, but libpq does not expose that.
- `PQsendQuery()`, the simple query protocol that `immediate = TRUE` uses, always returns text.
- `PQfformat(res, j)` reports the format of each column of a result, so a decoder never has to guess.
- Single-row mode (`PQsetSingleRowMode()`) and libpq 17's chunked rows mode work with both formats.

## Current state

- `PqResultImpl::bind_row()` sends with `PQsendQueryPrepared(..., resultFormat = 0)`, or with `PQsendQuery()` for `immediate = TRUE`.
- Parameters are sent as text, except `blob` parameters, which are already sent in binary format.
- `PqResultImpl::_cache::get_column_type_from_oid()` maps OIDs to a `DATA_TYPE`;
  `PqColumnDataSource` parses each cell's text with `atoi()`, `atof()`, `boost::lexical_cast<int64_t>()`,
  hand-written date and time parsers, and `PQunescapeBytea()`.
- Known problems of the text parsers, each with an open fix:
  - `money` text follows `lc_monetary`, so `atof()` returns 0 for `$1,234.56` (#654, fixed in #659 with a locale-aware parser).
  - `date` and `timestamp` parsers read fixed positions, so `infinity`, BC dates, and years beyond 9999 come back as garbage (#655, fixed in #660).
  - `oid` is parsed with `atoi()`, which wraps above 2^31 - 1 with a 64-bit `long` (Linux, macOS) and saturates at `INT_MAX` on Windows (reported in #632).
- `dbConnect()` sets `datestyle` to `iso, mdy` because the timestamp parser depends on it (#287).

## Design

### When results are binary

Binary is decided per execution, before it is sent, from the column description:

- Prepared queries (the default) are described with `PQdescribePrepared()` before the first execution,
  so the result OIDs are known when `bind_row()` sends the execution.
- If binary is allowed on the connection and every result column has a binary decoder for this server ("binary-eligible", see below),
  the execution requests binary results.
  Otherwise the whole result is requested in text format, exactly as today.
- A statement without result columns requests text; it makes no difference.
- `immediate = TRUE` stays text (see open question 2).
- The decision is stored in the column cache, so every parameter group of `dbBind()` uses the same format.
- The rule is "every OID has a binary decoder for this server", not "every OID is known":
  a type that #632's new mapping knows, such as an enum with character storage, still forces text until it has a binary decoder.

The fallback keeps every type without a binary decoder on its existing text path.
A type is binary-eligible only once its binary decoder reproduces today's R value,
or the differences are listed under "Behavior changes" and accepted.
Unknown and user-defined types (enums, composites, arrays, extension types such as PostGIS `geometry`) stay text
and keep their `pq_<typname>` character columns.
Domains need no special case: the server describes a domain column by its base type
(`SendRowDescriptionMessage()` in `printtup.c`, as #632 notes), so a domain over an eligible type is binary.
Eligibility checks exact built-in OIDs, so a user-defined type that shares a built-in's name is never eligible.
With the new type mapping of #632, binary representations of such types could later be exposed as blobs through `pq_raw()`.

### Decoders

Each decoder takes the cell bytes and length from `PQgetvalue()` and `PQgetlength()`, in network byte order,
and returns the same R value that the text parser returns today, unless listed under "Behavior changes".
The layouts follow the server's `*_send()` functions.

- `bool`: one byte.
- `int2`, `int4`: 2 and 4 bytes, both `DT_INT`; told apart by `PQgetlength()` or the OID.
- `oid`: unsigned 4 bytes.
  Today's `atoi()` wraps above 2^31 - 1 with a 64-bit `long` (Linux, macOS) but saturates at `INT_MAX` on Windows,
  so reproducing it needs a platform-specific decoder; `oid` is not binary-eligible until it is fixed on both paths (open question 6).
- `int8`: 8 bytes into `integer64`.
- `float4`, `float8`: IEEE 754, 4 or 8 bytes (see "Behavior changes" for `float4`).
- `numeric`: `ndigits`, `weight`, `sign`, `dscale`, then base-10000 digits.
  The special values NaN, `Infinity`, and `-Infinity` (PostgreSQL 14 and later) are signalled in `sign`.
  To stay bit-identical to today's `atof()`, the decoder writes the decimal digits and calls `strtod()` (see open question 7).
- `text`, `varchar`, `bpchar`, `name`, `unknown`, `json`: the text itself, in the client encoding, as in text format.
- `jsonb`: a version byte (1), then the text that `jsonb_out()` would give.
- `"char"` (OID 18): one byte; the decoder reproduces `charout()` of PostgreSQL 15 and later, which escapes bytes above 127 as `\ooo`.
  Before 15, `charout()` sent the byte as is, converted from the server encoding, while `charsend()` sends it unconverted,
  so `"char"` is binary-eligible only on servers from version 15.
- `bytea`: the raw bytes; no `PQunescapeBytea()` and no hex decoding.
- `void`: zero bytes, still `NULL` in the blob column.
- `uuid`: 16 bytes, formatted as lowercase `8-4-4-4-12` hex like `uuid_out()`.
- `date`: `int32` days since 2000-01-01; `INT32_MAX` and `INT32_MIN` are `infinity` and `-infinity`, decoded as `Inf` and `-Inf`.
- `time`: `int64` microseconds since midnight.
- `timetz`: `time` plus an `int32` zone offset in seconds west of UTC; the offset is dropped, as today.
- `timestamp`, `timestamptz`: `int64` microseconds since 2000-01-01 00:00:00 (UTC for `timestamptz`);
  `INT64_MAX` and `INT64_MIN` are the infinities.
  This requires the server parameter `integer_datetimes` to be `on`,
  which `PQparameterStatus()` reports without a round trip; it is `on` for every server since PostgreSQL 10, where the option was removed.
  If it is not `on`, these types are not binary-eligible.

Not binary-eligible in this design, so a result with such a column stays text:

- `money`: its binary form is an `int64` count of minor units, and the client still needs the number of fractional digits of `lc_monetary`,
  which the server does not report (open question 3).
- `interval`: today's R value is the server's text, which follows `IntervalStyle`; reproducing it from binary means reimplementing `interval_out()`.
- `xml`: its send function handles encoding differently from its text output (details unverified), and it is rare in results.
- Arrays, ranges, composites, network types, `tsvector`, enums, extension types, and every other OID not listed above.

### Where the decoders live

The text parsers and the binary decoders become shared functions,
used by the legacy column sources, the ALTREP columns of #632, and an Arrow sink (#631, on the row sink of #638).
This is phase 1 of #632 ("shared parsers"), extended by the format; this work owns it, and ALTREP phase 2 builds on it.

- Dispatch per column, not per value: `(format, oid, target type)` resolves to a decoder function once, when a sink's `begin()` runs,
  and the hot loop calls that function for each cell.
- A decoder takes the cell bytes and length and returns the value plus a status (ok, NA, parse failure).
  Decoders never warn; the caller counts failures and warns once per column and fetch, as #659 does for `money`.
- The format is decided once per result, at prepare time, so it is constant across all `dbBind()` groups and `dbFetch()` calls.
  `PqResultImpl::_cache` stores it, and the row sink's `begin()` receives it as one more vector,
  `begin(names, oids, fmods, formats, types)`, added in phase 2 on top of #638.
- How the ALTREP chunk stores values is #632's decision:
  there, fixed-width values are stored decoded in native form whatever the format,
  and only variable-width types and `numeric` keep their captured bytes (#632, open question 14).

### Parameters

Parameters stay in text format, with `blob` parameters in binary as today (see open question 5).
Binary parameters would avoid formatting numbers and timestamps in R,
but they require the client to know each parameter's type, which today the server infers from the query.

### Redshift and other PostgreSQL-compatible servers

- Redshift is based on an old PostgreSQL release and documents only a subset of the protocol.
  Whether it returns binary results for every eligible type, `numeric` in particular, is not verified (no Redshift cluster was available).
- Other servers that speak the protocol (CockroachDB, YugabyteDB, Materialize, and others) vary in their binary support.
- Many of them can be recognized from their `server_version`: Redshift reports `8.0.2`, YugabyteDB `11.2-YB-...`, CockroachDB `13.0.0`
  (PostgreSQL 10 and later never report three parts).
  A server that copies PostgreSQL's version format exactly cannot be told apart this way, and a list of product markers is open-ended.
- A connection argument controls the format (open question 1).
  The default, `"auto"` (decided in open question 1), is binary only when both hold, and text otherwise:
  - `PQserverVersion()` is at least 100000 (PostgreSQL 10), and `PQparameterStatus(conn, "server_version")` matches
    `^[0-9]+(\.[0-9]+)?((devel|alpha|beta|rc)[0-9]*)?( \(.*\))?$`,
    which accepts distribution builds such as `16.4 (Debian 16.4-1.pgdg120+1)` and rejects `11.2-YB-...`;
  - as a second guard, the server reports no parameter that marks another product, starting with CockroachDB's `crdb_version` (to be verified).
  PostgreSQL builds with extra version text, such as Percona's `17.0 - Percona Server for PostgreSQL ...` or `--with-extra-version`, fall back to text;
  this errs on the safe side, and users can request binary explicitly.
  `Redshift()` connections always default to text.
  The detection needs no round trip, since libpq receives both values in the `ParameterStatus` messages at connection time.
- Decoding is driven by `PQfformat()`, so a server that ignores the binary request and sends text stays correct;
  the remaining risk is a server that sends binary with a layout different from PostgreSQL's, which the connection argument lets users avoid.

### Behavior changes users would see

The fallback limits changes to eligible types.
The prototype's differential check found these on PostgreSQL 16 with UTF-8,
across edge values for every eligible type and 1e5 random values for `float4`, `float8`, `numeric`, and `timestamptz` (see "Benchmark").
Version-dependent paths (`float8` before 12, `"char"` before 15, `numeric` infinities before 14) were not run;
phase 2 adds a server version matrix.

- `float4`: PostgreSQL 12 and later send the shortest decimal that round-trips the `float4`, such as `0.1`,
  which `atof()` reads as the double nearest to 0.1.
  Binary delivers the `float4` itself, which widens to `0.100000001490116`.
  The binary value is the stored value; the text value is closer to what users typed (open question 4).
- `float8` on servers before PostgreSQL 12: text output has 15 significant digits unless `extra_float_digits` is raised,
  so values lose precision today; binary is exact.
- `date`, `timestamp`, `timestamptz`: `infinity`, BC dates, and years beyond 9999 become correct in binary
  (up to double precision, which loses microseconds in extreme years), independently of #660;
  for `timestamp` `infinity`, only together with the `fix_timezone()` change of the next item, which ships in the same phase.
- `timestamp` without time zone, `infinity`: binary decodes `Inf`, but `fix_timezone()` (`lubridate::force_tz()`) turns it into `NA`.
  `main`'s text path returns garbage instead, and with #660 it also ends in `NA`.
  Keeping `Inf` needs a change in `fix_timezone()`, which phase 2 makes for both paths, together with the binary switch.
- `timestamptz` in a session time zone whose UTC offset has seconds, such as local mean time before about 1900:
  `main`'s text parser ignores the seconds of the offset, so text is off by up to 59 seconds; binary is correct, as is text with #660.
- `timestamptz` in a session time zone with a nonzero offset: rare rounding differences of one ulp of the result,
  up to about 2.4e-7 seconds for present-day timestamps (7 of 1e5 values under `Asia/Kolkata`, largest observed 6e-8),
  because text adds the fraction before subtracting the offset; none in UTC, the default.
- `bytea`: identical values, without the hex escape and unescape.
- `timestamptz` no longer depends on the session's `TimeZone` or `DateStyle` for parsing;
  the values were already instants, so results are the same.

## Benchmark

A throwaway prototype (branch `claude/binary-transport-prototype`, source changes in
[`binary-transport-bench/prototype.patch`](binary-transport-bench/prototype.patch)) implements the decoders above
behind an environment variable.
Setup, scripts, raw results, and the differential check are in [`binary-transport-bench/`](binary-transport-bench/README.md).
Measured with PostgreSQL 16.15 and libpq 16.15 on the same machine over TCP, R 4.5.3, `dbGetQuery()` of 1e3 to 1e6 rows.

- Binary is faster where text parsing is expensive:
  `timestamptz` 0.58 to 0.85 of the text time, `float8` 0.65 to 0.89, `bytea` 0.67 to 0.83, `int8` about 0.8 from 1e4 rows,
  and a wide table of 20 mixed columns 0.72 to 0.81.
- For `int4`, `date`, `bool`, text, `numeric` (1.05), and `uuid` (up to 1.2), the ratios lie within the run-to-run noise of about 10%,
  so no difference can be claimed; `numeric` and `uuid` decoders build the string that text format delivers ready-made.
  Text and binary iterations were not interleaved, and 1e6 rows rest on 5 iterations, so only the effects above are outside the noise.
  Accumulating `numeric` digits directly into a double gives 0.71 to 0.88, at the cost of last-bit differences (open question 7).
- The whole `int4` fetch costs about 200 ns per row in either format.
  The hypothesis, not yet profiled, is that single-row mode's one `PGresult` per row dominates; this would cap what binary can save.
  Chunked rows mode (libpq 17, phase 7 of #632) and the ALTREP chunk would remove most of that overhead,
  after which decoding is a larger share and binary gains more.
- R-side memory allocation (`mem_alloc`) is the same in both formats, since the R vectors are the same; libpq's own allocations were not measured.
  On the wire, binary is smaller for most types but larger for `numeric(12,2)` (15.8 versus 11.9 bytes per value).
- The test suite passes in binary mode except one `float4` expectation in `test-dbWriteTable.R` (open question 4).

## Relation to other work

- #659 (`money`): unaffected, since results with `money` stay text; its parser remains the path for `money`.
  If open question 3 picks a binary decoder, #659's parser is still needed for `immediate = TRUE` and for servers in text mode.
- #660 (dates): still needed for text results (`immediate = TRUE`, Redshift, fallback);
  binary results get infinity and BC dates right without it.
- #632 (ALTREP): the shared decoders replace its phase 1 parsers.
  ALTREP phase 2 handles text only, so connections with `altrep = TRUE` get text results until ALTREP phase 2b,
  which depends on this work's phase 2 and lifts the restriction.
- #638 (row sink): `begin()` gains a `formats` vector in phase 2, so sinks can resolve decoders before the first row;
  #638 itself stays as it is.

## Phases

Each phase is one pull request.

1. Shared decoders: the text parsers move into the shared form without changing behavior, then the binary variants are added,
   unit-tested against the server's own output for edge values.
   This phase starts after #659 and #660 merge, so it carries their parsers instead of racing them.
2. The binary switch: eligibility check after `PQdescribePrepared()`, `resultFormat = 1`, `PQfformat()`-driven decoding,
   the `formats` argument of the row sink's `begin()` for every sink that exists by then,
   a per-connection "binary allowed" flag that the format decision also checks (off for `altrep = TRUE` until ALTREP phase 2b),
   the connection argument,
   the server detection of open question 1, `Inf` for infinite `timestamp` values in `fix_timezone()`,
   and the differential tests that run the whole suite in both formats, including a check that the format stays constant across `dbBind()` groups,
   on a matrix of server versions (at least 10, 11, 12, 14, 15, and the newest release, covering the boundaries of `float8`, `numeric` infinities, and `"char"`).
3. Optional: binary decoders for more types (`money`, `interval`), depending on open questions 3 and 4.

## Open questions

Posted as separate comments on the pull request.

1. Is binary the default, and how is it switched? Resolved: a `dbConnect()` argument with `"auto"` detection, as recommended.
2. What happens with `immediate = TRUE`?
3. Does `money` get a binary decoder?
4. Is the `float4` widening accepted?
5. Are parameters sent in binary format too?
6. Does `oid` stay on text until its own fix?
7. How is binary `numeric` converted to double?

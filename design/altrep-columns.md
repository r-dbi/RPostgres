# ALTREP-backed result columns

Status: design, not implemented.
Scope: the fetch path of RPostgres, from `dbSendQuery()` to the data frame that `dbFetch()` returns.

## Goal

Solve the data type problem with ALTREP.
Each `dbFetch(n)` call captures whatever libpq returns and holds it, for as many rows as are requested, including `n = Inf`.
Every column of the returned data frame is an ALTREP vector that references the captured chunk.
Double memory storage is accepted:
the captured data and a materialized R vector may coexist until the columns are garbage collected.

The type mapping follows three rules:

- Numbers use whatever R type is necessary to fit the PostgreSQL type:
  integer for `int2` and `int4`, double for wider types.
- Unknown data types become lists of raw vectors (blobs) holding the bytes libpq delivered.
- "Exciting" data types get an S3 class that lets conversion methods look at the underlying storage.

## The data type problem today

What users run into, by issue:

- #509 and #455: a user-defined enum arrives as a character vector with class `pq_NA`.
  - The class is `pq_<typname>`, where `typname` comes from a `pg_type` snapshot taken once in `dbConnect()`.
  - A type created after connecting has an OID that is not in the snapshot, so `typname` is `NA`.
  - Even with a correct name, the bare class `pq_mood` does not combine with character in vctrs,
    so `vctrs::vec_c()` and many tidyverse verbs fail after `dplyr::collect()`.
- #444: arrays such as `varchar[]` arrive as class `pq__varchar` holding the text literal `{a,b}`,
  and users parse it by hand.
- #132: extension types such as PostGIS `geometry` need a hook so that other packages can convert them.
- #182: `bigint` can only be set per connection, and it is applied as an R post-processing step.
- #539 (open PR, fixes #526): types are taken from `PQdescribePrepared()` and enforced,
  although some servers only resolve the result types at execution time.

## Current fetch path

How it works on `main` today:

- `dbSendQuery()` calls `result_create()`, which constructs `PqResultImpl`.
  - Unless `immediate = TRUE`, the statement is prepared with `PQprepare()`
    and described with `PQdescribePrepared()`; the description seeds the column cache (names, OIDs, `DATA_TYPE`s).
  - Without parameters, the query is sent right away;
    otherwise `dbBind()` sends one execution per parameter row ("group").
- Every execution is sent with `PQsendQueryPrepared(..., resultFormat = 0)` or `PQsendQuery()`,
  so results are always in **text format**.
- Right after sending, `PQsetSingleRowMode()` is called.
  - Every row arrives as its own `PGresult` with status `PGRES_SINGLE_TUPLE`, followed by a zero-row `PGRES_TUPLES_OK`.
  - `PqResultImpl::step()` holds exactly one `PGresult` (`pRes_`) at a time and clears it before getting the next one.
  - `wait_for_data()` polls the socket with `select()` and checks for interrupts once a second.
- `fetch_rows()` builds a `PqDataFrame` (a `DbDataFrame` with a `PqColumnDataSourceFactory`).
  - Per row, each `DbColumn` asks its `PqColumnDataSource` to parse row 0 of the current `PGresult`
    (`atoi()`, `atof()`, `boost::lexical_cast<int64_t>`, hand-written date and timestamp parsers, `PQunescapeBytea()`).
  - `DbColumnStorage` writes into a preallocated R vector of `n` rows, or, for `n = -1`,
    a vector of 100 rows that is reallocated with doubled capacity.
  - The value is parsed and copied immediately; nothing of the `PGresult` survives the row.
- Type inference is static, from the OID, in `PqResultImpl::_cache::get_column_type_from_oid()`:
  - `int2`, `int4`, `oid` → `DT_INT` (note: `oid` is unsigned 32-bit and overflows `atoi()` above 2^31 - 1).
  - `int8` → `DT_INT64`, always stored as `integer64`.
  - `numeric`, `float4`, `float8`, `money` → `DT_REAL` (note: `money` text such as `$1,000.00` does not parse with `atof()`).
  - `char`, `name`, `text`, `bpchar`, `varchar`, `interval`, `uuid`, `unknown` → `DT_STRING`.
  - `date` → `Date`; `time`, `timetz` → `hms` (the offset of `timetz` is dropped);
    `timestamp` and `timestamptz` → `POSIXct`.
  - `bool` → logical; `bytea` and `void` → `blob::blob`.
  - Everything else → `DT_STRING` with `known = FALSE`.
- On the R side, `dbFetch_PqResult()` post-processes the data frame:
  - `convert_bigint()` turns `integer64` into integer, double or character if the `bigint` slot asks for it.
  - `finalize_types()` sets class `pq_<typname>` on unknown columns, using the `conn@typnames` snapshot.
  - `fix_timezone()` calls `lubridate::with_tz()` and `force_tz()` for timestamps.
  - Every one of these steps allocates a new vector, so all of them must move or change for columns to stay lazy.
- `dbColumnInfo()` reports `name`, `type` (the SEXP type), `.oid`, `.known`, and `.typname` from the same snapshot.
- The minimum libpq is 9.0 (checked in `configure`), and `DESCRIPTION` says `R (>= 3.1.0)`.

## Design overview

### Data flow

1. `dbFetch(res, n)` calls into `PqResultImpl`, which drains libpq until it has `n` rows
   (or all rows for `n = -1`, or until the last execution of the last parameter group is done).
2. The contents of every `PGresult` are appended to one **chunk**, a C++ owner object created for this `dbFetch()` call.
3. When the drain stops, the chunk is frozen; it is never appended to again.
4. For each column, an ALTREP vector is created whose `data1` slot is an external pointer to the chunk
   and whose `data2` slot is `NULL` until the column is materialized.
5. The data frame is assembled from these columns with compact row names `c(NA, -n)`.
6. The next `dbFetch()` call creates a new chunk; chunks never share state.

The chunk holds a `std::shared_ptr` count, one per column plus one transient reference during the fetch.
The external pointer finalizer of each column drops its reference;
the last one frees the chunk and everything it holds.

### What the chunk holds

The chunk holds, for each column, the values exactly as libpq delivered them (text format bytes),
plus the metadata needed to interpret them:

- column names, OIDs, `PQfmod()` type modifiers, and the resolved type descriptor (see below);
- the number of rows;
- per column, a contiguous byte buffer, an offsets array, and a null bitmap.

The chunk **copies** the cell bytes out of each `PGresult` and then clears the `PGresult` (recommended, see open questions).
In single-row mode, keeping one `PGresult` per row is not viable:
every `PGresult` allocates its own memory blocks (at least about 2 KB in current libpq),
so a million retained rows would cost gigabytes before a single value is used.
A columnar copy is a `memcpy()` per cell, costs a few bytes of overhead per value,
and makes `Elt` and `Get_region` cache-friendly.
With chunked rows mode (below) the chunk may instead keep the `PGresult`s and index into them,
which avoids the copy; this stays an internal detail behind the chunk interface.

The chunk does not reference `PGconn`, `DbConnection`, or `PqResultImpl`.
libpq guarantees that a `PGresult` stays valid after its connection is closed, and the copied buffers do not need libpq at all.

### Draining libpq: single-row and chunked rows mode

- Today: `PQsetSingleRowMode()`, available since libpq 9.2.
  The design keeps it as the fallback for every libpq version the package supports.
- libpq 17 adds `PQsetChunkedRowsMode(conn, chunk_size)`, with results of status `PGRES_TUPLES_CHUNK`
  that hold up to `chunk_size` rows each.
  - `configure` and `configure.win` detect it with a compile test, or with the `LIBPQ_HAS_CHUNK_MODE` macro that libpq 17 defines.
  - When available, the drain uses chunked rows mode with a chunk size of `min(n, 10000)` rows for finite `n`, and 10000 otherwise.
  - Rows beyond `n` that arrive in the last `PGresult` are kept in a carry-over buffer of `PqResultImpl`
    and become the first rows of the next `dbFetch()` chunk.
  - Chunked rows mode cuts the per-row `PGresult` allocation and the per-row `PQgetResult()` call.
    It does not change the result, so both modes must produce identical data frames.
- No requirement on libpq ≥ 17; it is an optional speedup.
- Interrupt checking stays as it is: `wait_for_data()` before each `PQgetResult()`, plus a check every 1024 rows.
  On interrupt, the query is cancelled and the partially filled chunk is discarded.

### Text versus binary format

The current code requests text format for every column, and `PQsendQuery()` (used for `immediate = TRUE`) cannot request anything else.
This design keeps text format.

- All existing parsers keep working, and `immediate = TRUE` needs no special case.
- libpq's `resultFormat` is a single flag for all columns,
  so switching to binary means binary decoders for every type, including ones we do not know.
- Binary format would be faster for numbers and timestamps and would give unknown types their `send`/`recv` representation.
  It is a possible follow-up that this design does not block: the chunk stores bytes plus a per-column format flag.
- Consequence: the raw bytes of an unknown type are its **text output**, for example hex-encoded EWKB for PostGIS `geometry`.

### Type resolution

The type descriptor of a column is computed once per result from its OID and `PQfmod()`, and it decides the R storage and class.

- Built-in OIDs below 10000 that are hard-coded today stay hard-coded (no catalog access).
- For any other OID, the descriptor needs `typname`, `typtype`, `typcategory`, `typelem`, and `typbasetype` from `pg_type`.
  - The connection keeps a cache keyed by OID, seeded at `dbConnect()` as today (extended by these columns).
  - On a cache miss, the cache is refreshed for the missing OIDs only.
    - For prepared queries, this happens right after `PQdescribePrepared()`, while the connection is idle; this fixes #509.
    - For `immediate = TRUE`, the OIDs are only known once results arrive and the connection is busy.
      The column gets the descriptor "unresolved" with its OID;
      the cache is refreshed when the result completes or is cleared, so the next query sees the new type.
  - Domains (`typtype = 'd'`) resolve to their base type, so a domain over `int4` becomes integer.
- The descriptor is taken from the first `PGresult` of the actual execution, not from the prepare-time description,
  which is what #539 asks for.
  The check that all executions and statements return the same names and OIDs stays.

### ALTREP classes

One ALTREP class per R storage type, registered with `[[cpp11::init]]` at load time:

- `pq_altrep_integer` (`altinteger`), `pq_altrep_real` (`altreal`), `pq_altrep_logical` (`altlogical`),
  `pq_altrep_string` (`altstring`), and `pq_altrep_list` (`altlist`, R ≥ 4.3.0 only).
- Each instance stores the chunk pointer and the column index in `data1`, and the materialized vector in `data2`.
- Methods, for all classes:
  - `Length`: the chunk's row count.
  - `Elt(x, i)`: if materialized, read `data2`; otherwise parse cell `i` from the chunk buffer, without materializing.
  - `Get_region(x, i, n, buf)`: parse cells `i` to `i + n - 1` into `buf`; this is what `sum()`, `print()`, and friends use.
  - `Dataptr(x, writeable)`: materialize the whole column into a regular vector in `data2` and return its data pointer.
    This is the only path to a full materialization.
  - `Dataptr_or_null(x)`: the pointer if materialized, else `NULL`, so that R prefers `Elt` and `Get_region`.
  - `No_NA(x)`: true if the column's null bitmap is empty (known at freeze time).
  - `Is_sorted(x)`: unknown, except for zero or one row.
  - `Duplicate(x, deep)`: a new plain vector (materializing if needed);
    `Duplicate` is called when R code modifies a shared column, for example `x[1] <- 0L`.
  - `Inspect`: prints chunk address, column index, and materialization state, for debugging.
  - `Serialized_state`: not defined (see "Serialization").
- `pq_altrep_string` specifics:
  - `Elt` creates the `CHARSXP` with `Rf_mkCharLenCE(..., CE_UTF8)`.
    To avoid recreating it on every access, `data2` is allocated as a `STRSXP` on first `Elt` and filled lazily,
    with a "filled" bitmap in the chunk.
  - `Set_elt` materializes first.
- `pq_altrep_list` (bytea, unknown types): on R < 4.3.0 these columns are materialized eagerly, as today.

### R storage per PostgreSQL type

- `int2`, `int4` → integer.
  `Elt` parses with `strtol()`; no overflow is possible.
- `oid`, `xid`, `cid` (unsigned 32-bit) → double, which fixes the silent overflow of `oid` today.
- `int8` → depends on `bigint` (see "Interaction with `bigint`"):
  `integer64` (double storage reinterpreted as `int64_t`, class `integer64`), integer, double, or character.
- `float4`, `float8` → double, including `NaN`, `Infinity`, `-Infinity`.
- `numeric` → double, as today (see open questions).
- `money` → exciting type with class (its text depends on `lc_monetary`; parsing it as a number is wrong today).
- `bool` → logical.
- `char`, `name`, `text`, `bpchar`, `varchar`, `unknown` → character (plain, no class).
- `date` → double with class `Date`; `Elt` parses the date and returns days since epoch.
  `infinity` and `-infinity` map to `Inf` and `-Inf`.
- `timestamptz` → double with class `POSIXct`, `tzone` set to `timezone_out` in C++.
- `timestamp` → double with class `POSIXct`.
  The current R post-processing (`with_tz("UTC")` then `force_tz(timezone)`) needs the time zone database,
  so it stays in R for now and materializes these columns; moving it to C++ is a later phase.
- `time` → double with class `hms`/`difftime`, `units = "secs"`.
- `timetz` → exciting type (the offset is lost in `hms`).
- `interval`, `uuid`, `json`, `jsonb`, `xml`, `inet`, `cidr`, `macaddr`, arrays, enums, ranges, composites → exciting types.
- `bytea` → `blob::blob`, an ALTREP list whose `Elt` unescapes one cell with `PQunescapeBytea()` into a raw vector.
- `void` → `blob::blob` of `NULL` entries, as today.
- Unresolved or otherwise unknown types → `blob::blob` of raw vectors with the text bytes, plus the S3 class below.

### Materialization and memory

- A column is materialized when R asks for its data pointer:
  most vectorized arithmetic, `.Call()` into C code, `as.vector()` in some paths, `order()`, and data.table or dplyr internals.
  After that, `Elt` and `Get_region` read from `data2`.
- Until a column is garbage collected, the chunk's bytes for it stay alive, even when `data2` exists.
  This is the accepted "double memory storage":
  the text representation in the chunk plus the R vector coexist for materialized columns.
- Columns of one fetch share one chunk; the chunk is freed when the last of them is collected.
  A single column kept alive (for example `df$id` stored somewhere) keeps the whole chunk alive.
- Chunk memory is allocated with `malloc()` and is invisible to R's garbage collector,
  so R does not feel memory pressure from large chunks.
  An internal accessor reports the chunk size for tests and benchmarks,
  and the documentation recommends `rm()` plus `gc()` after large fetches.
- Nothing is materialized by `dbFetch()` itself, as long as the R side does not post-process (see below).

### R-side post-processing

`dbFetch_PqResult()` must not touch the data of ALTREP columns.

- `convert_bigint()` disappears: the C++ side creates the column in the requested `bigint` type.
- `finalize_types()` disappears: classes are set in C++ when the column is created.
- `fix_timezone()` only changes the `tzone` attribute for `timestamptz`, which is set in C++.
  It remains for `timestamp` without time zone (materializing), until a later phase.
- `sqlColumnToRownames()` only acts with `row.names = TRUE` or a matching column, as today.

### The S3 class for exciting types

Exciting types are those that have a meaningful R representation which RPostgres does not want to hard-code
(see open questions for the list).
Their columns get the class `c("pq_<typname>", "pq_<kind>", "pq_vctr")`, where `kind` is one of
`enum`, `array`, `range`, `composite`, `json`, `base` (derived from `typtype` and `typcategory`).

- Storage: an ALTREP character vector with the text representation, so that printing and `as.character()` keep working.
  Unknown types use `blob::blob` storage instead and get the same class prefix.
- Attributes, set when the column is created and valid without a connection:
  - `pq_oid`: the type OID (double);
  - `pq_typname`: the resolved type name, or `NA` when unresolved;
  - `pq_typmod`: the `PQfmod()` value;
  - `pq_elem`: for arrays, the OID and name of the element type.
- Generics exported by RPostgres:
  - `pq_text(x)`: the underlying text as a plain character vector, `NA` for SQL `NULL`.
  - `pq_raw(x)`: the underlying bytes as a `blob::blob`, `NULL` entries for SQL `NULL`.
  - `pq_type(x)`: a one-row data frame with `oid`, `typname`, `typtype`, `typcategory`, `elem`.
  - `pq_convert(x, ...)`: S3 generic that dispatches on the class vector;
    the default returns `x` unchanged.
    Methods provided by RPostgres:
    - `pq_convert.pq_enum()`: plain character (or factor with `levels = "db"`, which queries `pg_enum` and needs a connection);
    - `pq_convert.pq_array()`: a list of vectors, parsing one-dimensional array literals and converting the elements
      with the element type's mapping; multi-dimensional arrays become lists of arrays;
    - `pq_convert.pq_json()`: plain character with class `json` if jsonlite is installed, else plain character.
  - Other packages add methods for their types, for example `pq_convert.pq_geometry()` in sf,
    which reads `pq_text()` as hex EWKB; this answers #132.
- vctrs integration, registered conditionally when vctrs is loaded (vctrs stays in Suggests):
  `vec_ptype2()` and `vec_cast()` between `pq_vctr` and character, so that `vec_c()` and `bind_rows()` work (#455).
- `[`, `format()`, `print()`, and `as.character()` methods keep the class and attributes or return text as appropriate.

### Interaction with `bigint`

- `dbConnect(bigint = )` stays, with the same four values and the same default `"integer64"`.
- The value is passed to C++ at `result_create()`, and `int8` columns are created in that type directly:
  - `"integer64"`: double storage holding `int64_t` bits, class `integer64`; `Elt` parses with `strtoll()`.
  - `"integer"`: integer, `NA` for values outside the 32-bit range (with one warning per column at materialization).
  - `"numeric"`: double, exact up to 2^53.
  - `"character"`: character, the text as delivered, without a round trip through `integer64`.
- `dbSendQuery()`, `dbGetQuery()`, and `dbFetch()` gain a `bigint` argument that defaults to the connection's value (#182).
- `"numeric"` is what the request describes as "doubles for larger"; whether it becomes the default is an open question.

### `dbColumnInfo()`

- Reports the same names and OIDs as today, plus `.typname` from the refreshed cache (no more `NA` for new types).
- `type` reports the R storage type that `dbFetch()` will produce, honoring `bigint`.
- A new `.class` column reports the first element of the class vector (`integer64`, `Date`, `pq_mood`, ...).

### `dbBind()` and prepared statements

- Parameters only affect execution; result handling is the same.
- With several parameter groups, rows from consecutive executions go into the same chunk,
  exactly like they go into the same data frame today.
- Type information comes from the first result of the execution (see "Type resolution"), so #539 is subsumed.
  If #539 lands first, this design builds on it.

### `immediate = TRUE`

- Uses `PQsendQuery()`, so there is no prepare-time description; types come from the first result.
- Multiple statements still require identical column names and OIDs across queries.
- New user-defined types are unresolved for the first query that sees them (see "Type resolution"),
  which still gives a working column with `pq_oid` set, but without the `pq_<typname>` class.

### `dbClearResult()`, `dbDisconnect()`, and lifetime

- ALTREP columns stay valid after `dbClearResult()`, after `dbDisconnect()`, and after the connection is garbage collected.
  - The chunk holds no reference to `PqResultImpl`, `DbConnection`, or `PGconn`.
  - Type descriptors are copied into the chunk at freeze time.
  - `pq_convert()` methods that need the database (enum levels) take an explicit `conn` argument and fail clearly without it.
- `dbClearResult()` releases the `PqResultImpl` and any carry-over buffer, but not chunks returned by earlier fetches.
- As for any ALTREP class, columns cannot be used after the RPostgres DLL is unloaded;
  `.onUnload()` does not unregister the classes.

### Serialization

- `Serialized_state` is not defined (returns `NULL`), so `saveRDS()` and `serialize()` write the column as an ordinary vector.
  - The file can be read without RPostgres being installed, as today.
  - Serialization reads the column through `Elt`, `Get_region`, or the data pointer, so it may materialize the column.
- The S3 class and attributes of exciting types are serialized as usual and need RPostgres only for methods.

## R version requirement

- ALTREP exists since R 3.5.0, with integer, real, and string classes.
- The logical and raw classes appear later (R 3.6.0, to be confirmed against `R_ext/Altrep.h` in phase 1).
- ALTREP list (`VECSXP`) classes need R 4.3.0 (see R's NEWS: "ALTREP now supports VECSXP vectors").
- `DESCRIPTION` says `R (>= 3.1.0)`, which no longer reflects what is tested.
- Proposed: require R ≥ 3.6.0, and use `#if R_VERSION >= R_Version(4, 3, 0)` for lazy list columns,
  falling back to eager materialization of `bytea` and unknown columns on older R (see open questions).

## Performance and memory expectations

- `dbFetch()` time drops to network transfer plus a `memcpy()` per cell, with parsing deferred.
  - Largest gain: wide results where only a few columns are used, and `n = Inf` fetches that are immediately filtered or summarized
    by code that uses `Elt` or `Get_region`.
  - Single-row mode stays the bottleneck on libpq < 17; chunked rows mode should give a measurable speedup on top.
- Full materialization costs the same parsing as today, plus the copy.
- Memory: the chunk stores text plus 4 to 8 bytes of offset and one bit of null flag per cell.
  - An `int4` column takes about 4 to 15 bytes per value in the chunk, versus 4 bytes as an R integer.
  - Peak memory of a fully materialized fetch is roughly the size of the result in text plus the R data frame,
    compared to the R data frame plus one row today.
- No change for `dbExecute()` and statements without a result.

### Tests

- The existing test suite and DBItest specs pass unchanged, in both the legacy and the ALTREP mode, in CI.
- New tests in `tests/testthat/test-altrep.R`:
  - every built-in type round-trips with identical values and classes in both modes (`expect_identical()`);
  - columns are ALTREP after `dbFetch()` (via `.Internal(inspect())` or a test-only C++ helper) and not materialized;
  - `x[[i]]`, `sum()`, `print()`, `head()` do not materialize; `x[] <- ` and `.Call()` users do;
  - columns stay valid after `dbClearResult()`, `dbDisconnect()`, and `gc()`, including under `gctorture()` for a small result;
  - `saveRDS()` in one process and `readRDS()` in a fresh `callr` process without RPostgres attached;
  - `n = 0`, `n = 1`, `n = 5` repeated, `n = Inf`, all-`NULL` columns, zero-column statements;
  - parameter groups with `dbBind()`, multi-statement `immediate = TRUE`;
  - interrupts during the drain leave no chunk behind (existing `test-checkInterrupts.R` extended);
  - the regressions from #509, #455, #444, and #526 (with a type created after `dbConnect()`).
- Chunked rows mode and single-row mode produce identical results, tested where libpq ≥ 17 is available in CI.

### Benchmarks

A script under `design/bench/` (not built into the package) with `bench::mark()` against a local server:

- `generate_series()` tables of 10^4, 10^6, and 10^7 rows with integer, bigint, double, text, timestamp, and bytea columns;
- measured: `dbFetch()` time, time to first full materialization, `bench::mark()` allocations,
  and peak process RSS (chunk memory is outside R's heap);
- compared: `main`, the ALTREP mode with single-row mode, and the ALTREP mode with chunked rows mode.

## Implementation plan

Each phase is one pull request, behind an opt-in switch until the last phase.
The parallel native Arrow effort (modeled on RSQLite) is expected to touch the same fetch path:
`PqResultImpl.cpp/.h`, `PqDataFrame.cpp/.h`, `PqColumnDataSource.cpp/.h`, `result.cpp`, and `R/dbFetch_PqResult.R`.
Phase 0 is designed to be shared with it, and later phases add new files instead of editing these.

- Phase 0: drain refactoring, no behavior change.
  - Extract the loop in `PqResultImpl::fetch_rows()` into a "row sink" interface that receives each `PGresult`;
    the existing `PqDataFrame` becomes one sink, an Arrow builder can be another.
  - Touches `src/PqResultImpl.cpp`, `src/PqResultImpl.h`, `src/PqDataFrame.cpp`, `src/PqDataFrame.h`; adds `src/PqRowSink.h`.
  - Coordinate with the Arrow effort before starting; whichever lands first defines the interface.
- Phase 1: chunk owner object and numeric ALTREP columns.
  - `PqChunk` with columnar buffers, offsets, null bitmaps, and type descriptors; a sink that fills it.
  - ALTREP integer, real, and logical classes for `int2`, `int4`, `oid`, `int8` (the three non-character `bigint` values),
    `float4`, `float8`, `numeric`, `bool`; other types are materialized eagerly from the chunk.
  - Opt-in switch, `bigint` handled in C++, `convert_bigint()` skipped in ALTREP mode.
  - Adds `src/PqChunk.cpp/.h`, `src/PqAltrep.cpp/.h`; touches `src/result.cpp`, `src/PqResultImpl.cpp` (sink selection only),
    `src/cpp11.cpp` and `R/cpp11.R` (generated), `R/dbConnect_PqDriver.R`, `R/PqConnection.R`, `R/dbFetch_PqResult.R`,
    `R/dbSendQuery_PqConnection.R`, `DESCRIPTION`.
- Phase 2: strings.
  - ALTREP string class with lazy `CHARSXP` cache; text-like types and `bigint = "character"`.
  - Touches `src/PqAltrep.cpp/.h` and `src/PqChunk.cpp`.
- Phase 3: dates and times.
  - `date`, `time`, `timestamptz` lazy with classes and `tzone` set in C++; `timestamp` lazy, with R post-processing kept.
  - Touches `src/PqAltrep.cpp`, `src/PqChunk.cpp`, `src/PqUtils.cpp/.h` (parsers moved from `PqColumnDataSource.cpp`
    into shared functions, leaving `PqColumnDataSource` calling them), `R/PqResult.R`.
- Phase 4: type resolution and unknown types.
  - Extended `pg_type` cache with refresh on miss (#509), domains resolved to base types,
    types taken from the execution result (#539, #526).
  - `bytea` and unknown types as `blob::blob`, ALTREP list on R ≥ 4.3.0, eager otherwise.
  - Touches `src/PqResultImpl.cpp/.h` (cache only), `src/PqChunk.cpp`, `src/PqAltrep.cpp`,
    `R/dbConnect_PqDriver.R`, `R/PqResult.R`, `R/dbColumnInfo_PqResult.R`.
- Phase 5: exciting types.
  - The `pq_vctr` class family, attributes, `pq_text()`, `pq_raw()`, `pq_type()`, `pq_convert()` and its methods
    for enums, arrays, and JSON; conditional vctrs methods; documentation and a vignette section.
  - Mostly R: adds `R/pq_vctr.R`, `R/pq_convert.R`; touches `src/PqChunk.cpp` (class and attributes), `NAMESPACE`, `DESCRIPTION`.
- Phase 6: chunked rows mode.
  - `configure` and `configure.win` detection, the carry-over buffer, the benchmark script, and the CI job with libpq ≥ 17.
  - Touches `configure`, `configure.win`, `src/Makevars.in`, `src/Makevars.win`, `src/PqResultImpl.cpp/.h`.
- Phase 7: default switch.
  - Flip the default after a reverse dependency check, deprecate the legacy mode, and update `NEWS.md`.
  - Removing `DbDataFrame`, `DbColumn*`, and `PqColumnDataSource*` is a separate decision after a release cycle.

## What this design fixes and what it does not

- Fixes:
  - #509: types created after `dbConnect()` are resolved on a cache miss (prepared queries), or after the result (`immediate = TRUE`).
  - #455, in part: enums get a common superclass, vctrs methods, and `pq_convert()` to character or factor.
    They are not plain character by default (see open questions).
  - #444: arrays get `pq_convert()` to a list of typed vectors.
  - #132: extension packages get a stable hook (`pq_convert()` methods plus `pq_text()` and `pq_raw()`) and the OID.
  - #182: `bigint` per query, implemented without a post-processing copy.
  - #539 and #526: result types are taken from the execution, not from the prepare-time description.
  - Silent overflow of `oid` values and the broken parsing of `money`.
- Does not fix:
  - Binary format for results, and therefore the binary representation of extension types such as PostGIS `geometry`.
  - Composite (`record`) types into nested data frames; they get the class and text access only.
  - The time zone handling of `timestamp` without time zone, which still materializes in R.
  - Multi-statement `immediate = TRUE` queries with different column types.
  - Memory accounting of chunks in R's garbage collector.
  - Writing: `dbWriteTable()`, `dbAppendTable()`, and `dbBind()` encoding are unchanged.

## Open questions

Each question lists the alternatives, the recommended one first.

1. How does `int8` relate to the existing `bigint` argument?
   - (recommended) Keep `bigint` with its current values and default `"integer64"`, implement it in C++ at column creation,
     and add a per-query `bigint` argument to `dbSendQuery()`, `dbGetQuery()`, and `dbFetch()`.
   - Change the default to `"numeric"`, matching "doubles for larger", with a deprecation period for code that expects `integer64`.
   - Choose the type per chunk from the values ("whatever fits"): integer if all fit, else double, else `integer64`.
     Rejected because the type of a column would change between `dbFetch()` calls of the same result.
2. Which types count as "exciting" and get the `pq_vctr` class over character storage?
   - (recommended) Every type with a resolved `pg_type` entry that has no native mapping:
     enums, arrays, ranges, multiranges, composites, JSON, `uuid`, `interval`, `money`, `timetz`, network types, `xml`,
     and extension base types; only unresolved OIDs and pseudo-types are "unknown" and become blobs.
   - A curated list (enums, arrays, JSON, `uuid`, `interval`); everything else, including extension types, becomes a blob with the class.
   - Only enums and arrays; everything else keeps today's `pq_<typname>` character columns.
3. When are columns materialized, and how long does the captured data live?
   - (recommended) Materialize a column on its first `Dataptr` call;
     keep the chunk until all columns of the fetch are garbage collected, accepting double memory for materialized columns.
   - Additionally free a column's buffer in the chunk as soon as it is materialized, which removes the double storage
     at the cost of per-column bookkeeping; a follow-up if benchmarks show the need.
   - Materialize all columns when the result is cleared, so that chunks never outlive the result.
     Rejected because it gives up laziness for the common `dbGetQuery()` case.
4. Which R version is required?
   - (recommended) R ≥ 3.6.0 for the package, lazy list columns on R ≥ 4.3.0 only, eager list columns before.
   - R ≥ 4.3.0, which makes every column type lazy and removes the fallback code.
   - Keep R ≥ 3.1.0 and compile the ALTREP code only on R ≥ 3.5.0, keeping the legacy path for older R.
5. Is ALTREP opt-in first or the default right away?
   - (recommended) Opt-in through a connection argument (for example `dbConnect(altrep = TRUE)`,
     also settable with an option) for phases 1 to 6, then the default in phase 7, after a reverse dependency check.
   - Default from phase 1, with the legacy path as opt-out.
   - Opt-in per fetch only (`dbFetch(altrep = TRUE)`), never per connection.
6. How is `numeric` (decimal) represented?
   - (recommended) Double, as today, with the text available through a `numeric = "character"` connection argument
     for users who need exact values.
   - Use `PQfmod()`: integer for `numeric(p, 0)` with `p <= 9`, double otherwise; this changes the type of existing columns.
   - An exciting type with class `pq_numeric` over double storage, keeping `pq_text()` for exact values;
     risky because arithmetic keeps the class.
   - Character, always exact, but breaks most existing code.
7. Do unknown types become `blob::blob` or a plain list of raw vectors?
   - (recommended) `blob::blob` with the `pq_<typname>` and `pq_vctr` classes in front, since blob is already imported,
     prints well, and works with vctrs.
   - A plain list of raw vectors with only the `pq_` classes, which avoids depending on blob's internals for ALTREP lists.
   - Keep character storage of the text output for unknown types, as today.
8. Does the chunk copy cell bytes or keep `PGresult`s?
   - (recommended) Copy into columnar buffers and clear each `PGresult`; required for single-row mode,
     and simple to reason about.
   - Keep `PGresult`s when chunked rows mode is available and copy only in single-row mode, avoiding one copy on libpq ≥ 17.
9. Should enums be plain character by default (#455)?
   - (recommended) No: they get the exciting-type class with vctrs methods and `pq_convert()`, as the request asks.
   - Yes: plain character, with the type available through `dbColumnInfo()` only.
   - Factor with levels from `pg_enum`, which needs a catalog query per enum type at fetch time.

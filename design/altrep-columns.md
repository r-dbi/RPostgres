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

Two switches control the change (see open questions 5 and 6):

- `altrep`: whether columns are lazy ALTREP vectors backed by the chunk;
- `type_mapping`: whether the new type mapping applies; it defaults to `"v2"` when `altrep = TRUE` and to `"legacy"` otherwise.

With `altrep = TRUE, type_mapping = "legacy"`, `dbFetch()` returns the same values, classes, and warnings as today, only lazily.
This is what makes the existing test suite usable for the ALTREP machinery.

## The data type problem today

What users run into, by issue:

- #509 and #455: a user-defined enum arrives as a character vector with class `pq_NA`.
  - The class is `pq_<typname>`, where `typname` comes from a `pg_type` snapshot taken once in `dbConnect()`.
  - A type created after connecting has an OID that is not in the snapshot, so `typname` is `NA`.
  - Even with a correct name, the bare class `pq_mood` does not combine with character in vctrs,
    so `vctrs::vec_c()` and many tidyverse verbs fail after `dplyr::collect()`.
- #444: arrays such as `varchar[]` arrive as class `pq__varchar` holding the text literal `{a,b}`,
  and users parse it by hand.
- #132 (closed in 2017): extension types such as PostGIS `geometry` need a hook so that other packages can convert them;
  today that hook is only the `pq_<typname>` class over character.
- #182 (closed as completed) asked for `bigint` per query.
  The maintainer closed it with:
  "Now that we have ALTREP it feels more prudent to focus efforts on providing an ALTREP-based view on the data
  returned from the database, with conversion as necessary after fetching."
  This design is that view; it does not add a per-query `bigint` argument.
- #539 (open PR, fixes #526): types are taken from `PQdescribePrepared()` and enforced,
  although some servers only resolve the result types at execution time.

## Current fetch path

How it works on `main` today:

- `dbSendQuery()` calls `result_create()`, which constructs `PqResultImpl`.
  - Unless `immediate = TRUE`, the statement is prepared as the **unnamed statement** `""` with `PQprepare()`
    and described with `PQdescribePrepared()`; the description seeds the column cache (names, OIDs, `DATA_TYPE`s).
  - Without parameters, the query is sent right away;
    otherwise `dbBind()` sends one execution per parameter row ("group"),
    each with `PQsendQueryPrepared(conn, "", ...)` on the same unnamed statement.
- Every execution is sent with `PQsendQueryPrepared(..., resultFormat = 0)` or `PQsendQuery()`,
  so results are always in **text format**.
- Right after sending, `PQsetSingleRowMode()` is called.
  - Every row arrives as its own `PGresult` with status `PGRES_SINGLE_TUPLE`, followed by a zero-row `PGRES_TUPLES_OK`.
  - `PqResultImpl::step()` holds exactly one `PGresult` (`pRes_`) at a time and clears it before getting the next one.
- Interrupts:
  - `wait_for_data()` runs only before the first result of each execution,
    and it returns at once unless the connection was opened with `check_interrupts = TRUE` (default `FALSE`).
    In that case it polls the socket with `select()` and checks for interrupts once a second.
  - While rows are copied, `DbDataFrame::advance()` calls `cpp11::check_user_interrupt()` every 1024 rows.
- `fetch_rows()` builds a `PqDataFrame` (a `DbDataFrame` with a `PqColumnDataSourceFactory`).
  - Per row, each `DbColumn` asks its `PqColumnDataSource` to parse row 0 of the current `PGresult`
    (`atoi()`, `atof()`, `boost::lexical_cast<int64_t>`, hand-written date and timestamp parsers, `PQunescapeBytea()`).
  - For finite `n`, `DbColumnStorage` writes into one preallocated R vector of `n` rows.
  - For `n = -1`, it starts with a block of 100 rows; when a block is full, a new block of twice the capacity is chained,
    and `DbColumn::operator SEXP()` copies all blocks into a final vector of the exact length.
    The peak is therefore about two to three times the final column size.
  - The value is parsed and copied immediately; nothing of the `PGresult` survives the row.
- Type inference is static, from the OID, in `PqResultImpl::_cache::get_column_type_from_oid()`:
  - `int2`, `int4`, `oid` → `DT_INT` (note: `oid` is unsigned 32-bit; above 2^31 - 1, `atoi()` wraps on Linux and macOS
    and saturates at `INT_MAX` on Windows).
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
- The type snapshot `conn@typnames` is an S4 slot, filled from R by a `pg_type` query at the end of `dbConnect()`.
  Slots are copied by value, so C++ code inside `result_create()` cannot update it.
- `dbColumnInfo()` reports `name`, `type` (the SEXP type), `.oid`, `.known`, and `.typname` from the same snapshot.
- `configure` accepts libpq 9.0, but `PQsetSingleRowMode()` exists only since libpq 9.2,
  so 9.2 is the real minimum today.
  `DESCRIPTION` says `R (>= 3.1.0)`.

## Design overview

### Data flow

1. `dbFetch(res, n)` creates an ALTREP sink that accepts `n` rows (`remaining()` is -1 for `n = -1`)
   and calls `PqResultImpl::fetch_into(sink)` (see "Row sink").
2. `fetch_into()` drains libpq until `remaining()` returns 0
   or the last execution of the last parameter group is done,
   passing every row-bearing `PGresult` to `sink.append()`.
3. The sink copies the cells of each `PGresult` into one **chunk**, an owner object created for this `dbFetch()` call:
   variable-width cells as the bytes libpq delivered (text or binary, #667),
   fixed-width cells densely, as received in binary results and decoded once in text results (open question 14).
4. When the drain stops, the chunk is frozen; it is never appended to again.
   Per-column summaries (NA-producing cells, decoder failures, `int8` range checks, see below)
   are computed while copying and stored at freeze.
5. For each column, an ALTREP vector is created that references the chunk (see "ALTREP instances").
6. The data frame is assembled from these columns with compact row names `c(NA, -n)`.
7. The next `dbFetch()` call creates a new chunk; chunks never share state.

### Row sink (provided by phase 0, #638)

The parallel native Arrow effort, modeled on RSQLite, needs the same seam in the fetch path.
It builds the interface in its own behavior-neutral pull request off `main` (#638, branch `claude/fetch-row-sink`),
and ALTREP phase 2 builds on it.
The interface is `src/PqRowSink.h` as of commit 26bf0aae of #638 (comments shortened here):

```cpp
class PqRowSink {
public:
  virtual ~PqRowSink() {}

  // Once per fetch_into(), before the first append(), with the column cache.
  virtual void begin(
    const std::vector<std::string>& names,
    const std::vector<Oid>& oids,
    const std::vector<int>& fmods,
    const std::vector<DATA_TYPE>& types
  ) {}

  // Every row-bearing result; today one row each (single-row mode).
  virtual void append(const PGresult* res) = 0;

  // Rows the sink still accepts, -1 for unbounded.
  virtual int remaining() const = 0;
};
```

`PqResultImpl::fetch_into(PqRowSink& sink)` drives it; it has no `n_max` argument.
The existing data frame path becomes `PqDataFrameSink` (in `src/PqDataFrame.cpp/.h`), the legacy sink;
the ALTREP sink and an Arrow builder are two more.
Every sink declares its overrides with `override`.

What #638 specifies, and what the ALTREP sink relies on:

- `begin()` runs once per `fetch_into()`, before the first `append()`,
  with names, type OIDs, type modifiers (`PQfmod()`), and R data types from `PqResultImpl::_cache`.
  - #638 adds the type modifiers to `_cache`; they come from the first result that described the columns,
    and later results (parameter groups, statements) are compared on names and OIDs only, not on type modifiers.
  - The cache is final at that point, with one documented exception:
    for an immediate multi-statement query whose first row-bearing result has no columns,
    a later statement fills the cache during the loop.
    The sink keeps the columns it got in `begin()` (zero for the data frame sink, pinned in `test-immediate.R`);
    the ALTREP sink does the same.
- `append()` gets every row-bearing result.
  `fetch_into()` owns the `PGresult` and clears it right after the call,
  so the sink copies what it needs and keeps no pointer into it.
- `remaining()` is the only limit of the fetch loop, which checks it before each `append()` and stops when it returns 0;
  -1 means unbounded.
- `fetch_into()` checks for user interrupts every 1024 rows, so the ALTREP sink does not check for them itself.
- A sink may throw a C++ exception, but must not `longjmp` past C++ objects (call R through cpp11 or `cpp11::unwind_protect()`).
  After a throw, the sink is discarded, and the row that `append()` failed on is delivered again by the next fetch.
  For the ALTREP sink, a discarded sink leaves its chunk as unreferenced R memory (see "Chunk layout"),
  which the next garbage collection reclaims.
- In single-row mode every `PGresult` holds one row, so a sink never sees more rows than it accepts.
  Chunked rows mode (phase 7) amends the contract, see "Draining libpq"; #638 records this as a `TODO` in the header.
- The binary transport effort (#667) extends `begin()` in its phase 2, on top of #638, to
  `begin(names, oids, fmods, formats, types)`, with one result format per column from `_cache` (see "Text versus binary format").
  #667's phase 2 updates the signatures of the sinks that exist then; each sink learns to handle binary results in its own effort.
  - ALTREP phase 2 overrides whichever `begin()` is on `main` when it lands and handles text results only.
    To keep binary results away from the ALTREP sink, phase 2 forces text results on connections with `altrep = TRUE`:
    the format decision of #667 checks a per-connection "binary allowed" flag, as #667 names it,
    which is off for `altrep = TRUE` (whichever of ALTREP phase 2 and #667's phase 2 lands second adds this check).
    `altrep = TRUE` keeps text even when binary was requested explicitly with #667's connection argument, until phase 2b.
    Whether binary is allowed is a per-connection setting; the format itself is still chosen per result,
    and only the chunked-rows decision is build-time (see "Draining libpq").
  - ALTREP phase 2b overrides the five-argument `begin()`, adds binary results, and lifts the restriction.
    It depends on both ALTREP phase 2 and #667's phase 2 (see "Implementation plan").
  - The Arrow sink likewise learns binary results in the Arrow effort, not in #667.
  - Every sink resolves one decoder per column in `begin()`.

### Chunk layout

The chunk holds, for each column, the captured values plus the metadata needed to interpret them,
including the format of each column.
All bulk memory is owned by R objects, so that R's garbage collector sees it (see open question 7).
There are two layouts per column, the first agreed with #667:

- **Dense**, for fixed-width types:
  `bool` (1 byte), `int2` (2), `int4`, `oid`, `date`, `float4` (4), `int8`, `float8`, `time`, `timestamp`, `timestamptz` (8),
  `timetz` (12), and `uuid` (16).
  Binary `oid` depends on #667's open question 6; until it is resolved, `oid` is not binary-eligible and stays text.
  - In binary results, values are stored at their native width, in network byte order as received,
    with a null bitmap and no offsets and no NUL.
    `append()` checks that `PQgetlength()` equals the native width and fails the fetch with an error naming the column otherwise.
    `Elt` and `Get_region` are a load plus a byte swap (plus the conversion to the R type, for example epoch shifts for dates).
  - In text results, the types with an R numeric storage are decoded once in `append()` and stored densely,
    in host byte order, as the value R stores (open question 14):
    - `bool`, `int2`, `int4` as `int32` (R logical or integer),
      and `oid` as `int32` (legacy, as today on each platform: wrapped on Linux and macOS, saturated on Windows) or `double` (v2);
    - `int8` as `int64`, converted to the `bigint` target in `Elt`;
    - `float4`, `float8`, and, in the legacy mapping, `money` as `double`;
    - `date` as `double` days since 1970-01-01 (`Inf` and `-Inf` for the infinities);
    - `time` as `double` seconds since midnight, and `timetz` in the legacy mapping the same way,
      dropping the offset as `main` does (it maps `timetz` to `DT_TIME`, `hms`);
    - `timestamp` and `timestamptz` as `double` seconds since 1970-01-01 UTC.
    `Elt` and `Get_region` are then a load, except for `int8`.
  - `numeric` is decoded in `append()` in both formats (text and binary) into a dense `double`,
    which serves `Elt`, the NaN check for `No_NA`, and the failure counts;
    it also keeps its captured bytes in the offsets layout, so that `pq_text()` stays exact.
    A `numeric` column therefore holds two chains: a dense chain and an offsets chain with its index.
  - A SQL `NULL` cell occupies its slot with zero bytes and is flagged in the bitmap.
  - `Dataptr` fills `data2` one block at a time.
- **Offsets**, for every variable-width type, for `uuid` in text results,
  for `timetz` in text results where the target is character (v2 `pq_timetz`), for v2 `money` (always text, see #667),
  for the second chain of `numeric`, and for unknown types, as described next.
  Binary `bytea` is stored as raw bytes and needs no unescaping.

Both layouts use the same chained, geometrically growing blocks:

- The chunk is an R list, the **owner**, with one element per column and one element for metadata.
- Per column:
  - data blocks (both layouts): a chain of `RAWSXP` vectors, filled sequentially and never copied;
    block sizes grow geometrically, from 4 KiB doubling up to 256 KiB;
    when the next cell does not fit, the block is closed and a new one is started;
    a cell larger than a quarter of the current block size gets a block of its own, so no cell spans two blocks;
  - an index (offsets layout only): `n + 1` 64-bit offsets for `n` rows,
    where offset `i` is the start of cell `i` and offset `n` the end of the last cell;
    offsets count the virtual concatenation of the **used** bytes of all data blocks, so the unused tail of a closed block is not counted,
    and they are monotonically non-decreasing;
    the offsets live in a chain of `RAWSXP` index blocks, from 256 entries doubling up to 64 Ki entries,
    so the index is never copied, grown in place, or trimmed;
  - when `remaining()` is bounded at `begin()`, the first data and index blocks are sized from it (within the same limits),
    so a small fetch needs one block of each;
  - a null bitmap (one bit per row) and the null count;
  - a small array of block start offsets (start rows, for dense columns), so that row `i` maps to its block by binary search,
    and sequential access (`Get_region`) walks blocks without searching.
- Each offsets-layout cell is copied with a trailing NUL, in either format, so text cells can be handed to C functions directly;
  the decoders of #667 take an explicit length and do not rely on it, which matters for binary cells that contain NUL bytes.
  The length of a cell is the difference of two consecutive offsets minus one.
  A SQL `NULL` cell stores an empty value (a single NUL byte) and is flagged in the null bitmap,
  so the length is never negative.
- Metadata, stored as R vectors in the owner: column names, OIDs, `PQfmod()` type modifiers, formats, layouts,
  the resolved type descriptors, the row count, and the per-column summaries.
- The chunk does not reference `PGconn`, `DbConnection`, or `PqResultImpl`.

The chunk **copies** cells and does not keep `PGresult`s (see open question 8).
In single-row mode, keeping one `PGresult` per row is not viable:
we expect every `PGresult` to allocate at least one memory block of about 2 KB (libpq's result block size),
so a million retained rows would cost gigabytes before a single value is used.
We expect the copy to be cheap compared to network transfer and to the per-row `PQgetResult()` call; benchmarks will tell.

### Draining libpq: single-row and chunked rows mode

- Today: `PQsetSingleRowMode()`, which requires libpq ≥ 9.2.
  The design keeps it as the fallback for every libpq version the package supports,
  and `configure` should be corrected to require 9.2.
- libpq 17 adds `PQsetChunkedRowsMode(conn, chunk_size)`, with results of status `PGRES_TUPLES_CHUNK`
  that hold up to `chunk_size` rows each.
  - The mode is set right after sending the query, before `n` of the first `dbFetch()` is known,
    so the chunk size is fixed (proposed: 1000 rows, tuned by benchmarks).
  - A `PGresult` can hold more rows than the sink accepts, so the rest must survive until the next `dbFetch()`.
    This keeps a `PGresult` alive past `append()`, which the current sink contract does not allow.
    The amended contract, to be agreed with the Arrow effort in phase 7:
    - `append(const PGresult* res, int first_row, int n_rows)`: the sink copies rows `first_row` to `first_row + n_rows - 1`,
      with `n_rows` never above `remaining()` unless `remaining()` is -1; it still never owns `res`;
    - `fetch_into()` owns the `PGresult` and the row offset into it,
      keeps the result across `dbFetch()` calls while rows are left, and clears it once fully consumed;
    - `dbClearResult()` clears a partly consumed result.
    The chunk still copies (open question 8): only `PqResultImpl` holds a `PGresult`, and at most one.
  - The mode is set right after sending the query, before any sink exists,
    so the decision cannot depend on the sink; it depends on the build alone.
    Therefore every sink (`PqDataFrameSink`, the ALTREP sink, and the Arrow sink) implements the amended `append()` in phase 7,
    and chunked rows mode stays off until all of them do.
    It then applies to `altrep = FALSE` as well; the legacy path's results must not change.
  - The legacy column sources hard-code row 0 (`PqResultSource::get_row()` returns 0 in #638),
    so phase 7 also makes them read the current row.
  - Detection is build-time only: `configure` and `configure.win` check for `PQsetChunkedRowsMode()` with a compile and link test.
    A binary built against libpq 17 needs libpq ≥ 17 at run time, like any binary linked against a newer shared library;
    a run-time `PQlibVersion()` check cannot help, because a missing symbol already fails at load time.
  - Chunked rows mode must give identical data frames to single-row mode.

### Text versus binary format

The binary transport effort (#667, `design/binary-transport.md`) switches results to libpq's binary format where it can.
This design follows the points agreed with it:

- The format is chosen per result, once, at prepare time, after `PQdescribePrepared()`:
  binary if every result column's OID has a binary decoder, otherwise text for the whole result.
  libpq offers one `resultFormat` flag per execution, not per column.
  The decision is stored in `_cache`, so every `dbBind()` group and every `dbFetch()` of a result uses the same format,
  and the row sink receives it in `begin()` (see "Row sink").
- `immediate = TRUE` stays text, because `PQsendQuery()` cannot request anything else.
- Unknown and user-defined types (enums, composites, arrays, extension types such as PostGIS `geometry`) have no binary decoder,
  so a result with such a column stays text by this fallback.
  Their captured bytes are therefore their **text output**, for example hex-encoded EWKB for `geometry`.
- `money` stays text even where binary is used (#667, open question 3 there), so a result with a `money` column is text.
- Eligibility follows the agreed rule, "binary if every OID has a binary decoder", independently of `type_mapping`;
  #667's `_cache` code does not know the mapping.
  The v2 targets are produced from the decoded values in the ALTREP code:
  - `int8` is decoded to `int64` and converted to double, integer, or `integer64` from there
    (phase 2 for text results, phase 2b for binary results), or formatted as character
    (phase 3, from `int64` in either format; for binary results once phase 2b is in);
  - `oid` is decoded as unsigned and converted to double (phase 6);
    binary `oid` waits for #667's open question 6, and until then `oid` columns are text;
  - `timetz`, which becomes `pq_timetz` over character in v2, is formatted from binary by a small formatter in RPostgres
    (time plus offset, like the server's `timetz_out()`), added in phase 6 with `pq_timetz`;
  - `uuid` uses #667's formatter.
- `PQfformat()` of the first result confirms the format per column.
  From phase 5 on, an execution can return a different type than the description (the case of #526).
  A binary column whose execution type has no binary decoder is then handled by mapping:
  - v2: it is stored as an unknown type, as a blob of the captured bytes with `pq_format = "binary"`, never as character,
    because binary bytes need not be valid text for `Rf_mkCharLenCE()`;
    this is the one exception to "storage is chosen from the OID alone" (see "Type cache and resolution");
  - legacy: `dbFetch()` fails with its own error, for example
    "Column `x` has type `foo` at execution, which differs from its prepared type and cannot be decoded from a binary result;
    use `immediate = TRUE` or cast the column".
  Before phase 5 the prepare-time types are enforced, and such a mismatch fails as it does today.
- In v2, `pq_raw()` exposes the bytes as captured, and the chunk records the format, so callers can tell text from binary
  (see "The S3 class for exciting types").

#667's benchmark (https://github.com/r-dbi/RPostgres/pull/667#issuecomment-7259039998) measured on the legacy path,
with PostgreSQL and libpq 16.15:
binary takes 0.58 to 0.85 of the text time for `timestamptz`, 0.65 to 0.89 for `float8`, 0.67 to 0.83 for `bytea`,
about 0.8 for `int8` from 1e4 rows, and 0.72 to 0.81 for a table of 20 mixed columns;
it makes no difference for `int4`, `date`, `bool`, and text, and is slightly slower for `numeric` and `uuid`.
The same benchmark found that the fetch loop costs about 200 ns per row in either format,
because single-row mode allocates a `PGresult` per row,
which caps what binary can save until chunked rows mode and the ALTREP chunk remove that overhead.

### Type cache and resolution

The type descriptor of a column is computed once per result from its OID and `PQfmod()`,
and it decides the R storage and class.

- The `pg_type` cache moves into the C++ `DbConnection`, as a map from OID to
  `typname`, `typtype`, `typcategory`, `typelem`, and `typbasetype`.
  - It is seeded in `dbConnect()` as today (with the extra columns), from C++ or by passing the query result to C++ once.
  - `conn@typnames` stays as a read-only snapshot for compatibility; `type_lookup()` and `dbColumnInfo()` ask the C++ cache.
- Storage is chosen from the OID alone, so that resolving a type later never changes a column's storage
  (see open question 9):
  - built-in OIDs (below 16384, PostgreSQL's first normal object ID) map through a static table;
  - user-defined OIDs (16384 and above) always get the storage of their class family, resolved or not;
  - resolution only adds the `pq_<typname>` and `pq_<kind>` classes and attributes;
  - one exception, the v2 blob from phase 6 (with the legacy error from phase 5):
    a column of a binary result whose type at execution differs from its description
    and has no binary decoder is stored as a blob with `pq_format = "binary"`, whatever its OID
    (see "Text versus binary format").
  - Domains need no special case: the server's `SendRowDescriptionMessage()` (`src/backend/access/common/printtup.c`)
    sends the base type and type modifier for a domain column, so a domain never appears as a result OID.
    This also covers the `information_schema` domains, whose OIDs (12000 to 16383) are below the first normal object ID.
- Refreshing the cache on a miss:
  - For prepared queries, the miss is known right after `PQdescribePrepared()`, while the connection is idle.
    The catalog query destroys the unnamed statement `""` that `PQprepare()` created and that every `bind_row()` executes
    (a simple query or another unnamed `Parse` replaces it).
    Therefore, after the catalog query, `PqResultImpl` prepares the user query as `""` again and checks the new description.
    This costs two extra round trips, only on a miss (see open question 10 for alternatives).
  - The refresh is skipped when `PQtransactionStatus()` is `PQTRANS_INERROR`, because any query would fail;
    the columns then stay unresolved.
  - For `immediate = TRUE`, OIDs are only known once results arrive and the connection is busy.
    No catalog query runs during the result, and none runs at `step_done()` or at `dbClearResult()`,
    because further statements of a multi-statement query may still be pending or the transaction may be aborted.
    The missing OIDs are recorded, and the refresh happens at the start of the next `dbSendQuery()` on an idle connection
    with a usable transaction state.
- The descriptor is taken from the first `PGresult` of the actual execution, not from the prepare-time description,
  which is what #539 asks for.
  `_cache::set()` fills the cache only on its first initialization (from the prepare-time description), also in #638,
  so this needs `_cache` changes in phase 5: the first execution result re-fills names, OIDs, and type modifiers,
  before `fetch_into()` calls `begin()`.
  The check that all executions and statements return the same names and OIDs stays.
- Whether this cache and refresh also apply to `altrep = FALSE` is open question 13.

### ALTREP instances

One ALTREP class per R storage type, registered with `[[cpp11::init]]` at load time:
`pq_altrep_integer` (`altinteger`), `pq_altrep_real` (`altreal`), `pq_altrep_logical` (`altlogical`),
`pq_altrep_string` (`altstring`), and `pq_altrep_list` (`altlist`, R ≥ 4.3.0 only).

- Each instance has:
  - `data1`: a small R list, the per-instance **view**: the chunk owner, a `RAWSXP` with the column index and state flags,
    and, for strings and lists, a `RAWSXP` fill bitmap;
    the chunk lives as long as any instance that references it;
  - `data2`: `NULL`, or the materialized vector.
- All state, of the chunk and of the views, lives in R objects; no C++ heap object and no C finalizer is involved.
  Nothing can leak between allocation and registration, and no finalizer can point into an unloaded DLL.
- Rules for the view:
  - `Duplicate` creates a fresh view list with fresh flag and bitmap `RAWSXP`s; it never uses `shallow_duplicate()` on `data1`,
    which would share the flags and the bitmap between instances.
  - Duplicating a partly filled string or list column either starts the copy with an empty bitmap and `data2 = NULL`,
    or copies `data2` and the bitmap together; never one without the other.
  - The view and a newly allocated `data2` stay protected across every allocation until both are stored in the instance.
- Per-instance state, never in the shared chunk:
  - `dirty`: set when `Dataptr(x, writeable = TRUE)` was handed out;
    after that, `No_NA` and `Is_sorted` return "unknown", because the caller may have written through the pointer.
    `INTEGER()` and `REAL()` request a writable pointer, so in practice `dirty` is set for almost every materialized column;
  - for strings and lists, a fill bitmap and fill count for the lazily filled `data2`.
- Materialization means: allocate `data2` as a plain vector and fill it from the chunk.
  It happens only through `Dataptr` and `Set_elt`.
  `Duplicate` and `Extract_subset` never materialize the source instance.

Methods per class:

- `pq_altrep_integer`, `pq_altrep_real`, `pq_altrep_logical`:
  - `Length`: the chunk's row count.
  - `Elt(x, i)`: read `data2` if materialized, otherwise load cell `i` from the dense block
    (for binary results with a byte swap and the conversion to the R type); never allocates.
  - `Get_region(x, i, n, buf)`: the same for a range, walking blocks sequentially; used by `sum()`, `print()`, and others.
  - `Dataptr(x, writeable)`: materialize, then return the pointer; sets `dirty` if `writeable`.
  - `Dataptr_or_null(x)`: the pointer if materialized, else `NULL`, so that R prefers `Elt` and `Get_region`.
  - `No_NA(x)`: true if the column has no NA-producing cells and the instance is not dirty.
    A cell is NA-producing if it is SQL `NULL`, its decoder reports NA or a parse failure,
    or its decoded value equals the storage type's NA.
    This is computed in `append()` from the value that is decoded there anyway (text results, open question 14)
    or from the binary value, without an extra pass:
    - double storage: a value that is NaN (an `isnan()` test, not a bit-pattern comparison, since many bit patterns are NaN;
      R's `anyNA()` is true for `NaN`) for `float4`, `float8`, and `numeric`;
    - integer storage: `NA_INTEGER`, which covers the `int4` value -2147483648 and,
      on the legacy path, as today on each platform, the `oid` value 2^31, which `atoi()` wraps to it on Linux and macOS
      (on Windows, `atoi()` saturates at `INT_MAX`, which is not `NA`);
    - `bigint = "integer"`: values outside the 32-bit range and -2147483648, as `bit64::as.integer()` gives today;
    - `bigint = "integer64"`: the value -9223372036854775808, whose bits are `NA_integer64`;
    - legacy mapping with `bigint = "numeric"` or `"character"`: the same value, which is `NA` after today's conversion.
    With `type_mapping = "legacy"`, the C++ code reproduces each of these `NA`s exactly as today's path produces them.
  - `Is_sorted(x)`: unknown, except for zero or one row and not dirty.
  - `Duplicate(x, deep)`: if not materialized, a new ALTREP instance with a new view on the same chunk;
    if materialized, a plain copy of `data2`.
    This matters because `attr<-`, `class<-`, `unclass()`, and vctrs proxies duplicate their argument.
  - `Extract_subset(x, indx, call)`: for in-range positive integer or double indices, a plain vector of the selected elements,
    read with `Elt`; `NULL` (letting R handle it) for anything else.
    R's default subsetting of ALTREP vectors already uses the `*_ELT` accessors, so this is an optimization, not a requirement.
  - `Inspect`: chunk address, column index, materialization and dirty state.
- `pq_altrep_string` (R's `altstring` has no `Get_region`):
  - `Length`, `Dataptr_or_null`, `No_NA` (nulls only), `Is_sorted`, `Duplicate`, `Inspect` as above.
  - `Elt(x, i)`: if `data2` is not yet allocated, allocate it as a `STRSXP` of the full length;
    if element `i` is not filled, create it with `Rf_mkCharLenCE(..., CE_UTF8)`, store it, and mark it filled.
    Dense-backed string columns (binary `uuid`, binary v2 `timetz`, `bigint = "character"`) are first formatted
    into a stack buffer, which is then passed to `Rf_mkCharLenCE()`.
    The first `Elt` therefore costs a full-length vector of pointers (8 bytes per row), even for one element.
  - `Extract_subset(x, indx, call)`: creates the `CHARSXP`s of the selected elements directly, without allocating `data2`,
    so `head()` stays cheap.
  - `Dataptr(x, writeable)`: fill all remaining elements, then return the pointer.
  - `Dataptr_or_null(x)`: non-`NULL` only when every element is filled, never for a partly filled `data2`.
  - `Set_elt(x, i, v)`: fill all remaining elements first (materialization), then set the element and mark the instance dirty.
- `pq_altrep_list` (R's `altlist` has no `Get_region`, `No_NA`, or `Is_sorted`):
  - `Length`, `Dataptr`, `Dataptr_or_null`, `Duplicate`, `Extract_subset`, `Inspect` as for strings.
  - `Elt(x, i)`: like strings, with a raw vector created by `PQunescapeBytea()` for text `bytea`,
    or by copying the cell bytes for binary `bytea` and for unknown types.
  - `Set_elt(x, i, v)`: like strings.
  - On R < 4.3.0, these columns are materialized eagerly at freeze time.
- `Serialized_state` is not defined for any class (see "Serialization").

### Safety of the ALTREP methods

ALTREP methods are called by R at arbitrary points, from C code that does not expect C++ exceptions.

- No C++ exception escapes an ALTREP method.
  Decoding uses the shared decoders of #667's phase 1 (see "Decoders"), which neither throw nor warn,
  not `boost::lexical_cast`; any code that can throw (allocation) is wrapped and turned into an R error after cleanup.
- No C++ object with a non-trivial destructor is live on the stack across an R API call that can `longjmp`
  (`Rf_allocVector()`, `Rf_mkCharLenCE()`, `Rf_error()`); where that is unavoidable, the call goes through `cpp11::unwind_protect()`.
  All persistent state lives in R objects, so a `longjmp` cannot leak it.
- ALTREP methods emit no warnings.
  A lazy warning would fire at an arbitrary time and turn into an error under `options(warn = 2)`.
  Conditions that need a warning are detected while copying and reported by `dbFetch()`, once per column and fetch:
  - decoder failures, with **both mappings**: the legacy mapping reproduces today's warnings exactly,
    such as the one #659 gives for unparseable `money`;
  - **only with `type_mapping = "v2"`**: `bigint = "integer"` values outside the 32-bit range,
    and `int8` values outside ±2^53 when converted to double, which lose precision.
    `int8` cells are decoded to `int64` in either format (from text in `append()`, open question 14; from binary by a byte swap),
    so the range check is a comparison of that `int64`.
  With `type_mapping = "legacy"`, the `int8` values become `NA` or lose precision silently,
  as today, where `convert_bigint()` wraps the conversion in `suppressWarnings()`.
- Thread safety: the numeric `Elt` and `Get_region` methods only read the chunk and do not allocate.
  The lazy string and list `Elt` methods allocate R objects and write `data2`, and they are **not thread-safe**.
  Code that reads columns from several threads must call `DATAPTR()` (materialize) on the main thread first.
- DLL unload: there are no C finalizers (see "ALTREP instances"), so nothing points into the DLL after it is unloaded,
  except the ALTREP class methods themselves; as for any ALTREP class, columns cannot be used after the DLL is unloaded.
  `R_init_RPostgres()` is generated in `src/cpp11.cpp`, and the class registration goes through `[[cpp11::init]]`.
  The hooks in `src/RPostgres-init.c` (`R_init_mypackage()`, `R_unload_mylib()`) are misnamed and never run;
  fixing them (and the Windows `WSAStartup()` they intend) is a separate change.

### Decoders

The shared decoders are phase 1 of this plan, now owned by the binary transport effort (#667, its phase 1).

- A decoder takes `(format, bytes, len)` and returns the value plus a status: ok, NA, or parse failure.
  Text and binary variants live side by side, and both reproduce today's R values except where #667 lists behavior changes.
- Decoders are resolved once per column in the sink's `begin()`, from format, OID, and target type; the hot loop only calls them.
- Decoders never warn.
  The ALTREP sink counts NA and failure statuses while copying, and `dbFetch()` warns once per column and fetch,
  as #659 does for `money`.
- With open question 14 answered as recommended, fixed-width text cells are decoded in `append()` and stored decoded,
  so every fallible decode happens there once, and a lazy `Elt` never meets a failure that `dbFetch()` did not report.
  Variable-width cells that are not decoded at copy (strings, blobs, unknown types) have no failing decoder.
  Dense binary columns cannot fail to decode once the length check in `append()` has passed;
  binary `numeric`, which is variable-width, is decoded in `append()` like text `numeric` and counted there.
- #667's phase 1 starts after #659 (`money`) and #660 (dates) merge and carries their text parsers.

### R storage per PostgreSQL type, with `type_mapping = "v2"`

- `int2`, `int4` → integer.
- `oid`, `xid`, `cid` (unsigned 32-bit) → double, which fixes the silent overflow of `oid` today.
- `int8` → double by default, `integer64`, integer, or character if `bigint` was set explicitly (see "Interaction with `bigint`");
  the chunk always holds the `int64` value.
- `float4`, `float8` → double, including `NaN`, `Infinity`, `-Infinity`.
- `numeric` → double, as today (see open question 4).
- `bool` → logical.
- `char`, `name`, `text`, `bpchar`, `varchar`, `unknown` → character (plain, no class).
- `date` → double with class `Date`; `infinity` and `-infinity` map to `Inf` and `-Inf`.
- `timestamptz` → double with class `POSIXct`, `tzone` set to `timezone_out` in C++.
- `timestamp` → double with class `POSIXct`.
  The current R post-processing (`with_tz("UTC")` then `force_tz(timezone)`) needs the time zone database,
  so it stays in R for now and materializes these columns; moving it to C++ is a later phase.
- `time` → double with class `hms`/`difftime`, `units = "secs"`.
- Built-in exciting types → `pq_vctr` over character (see "The S3 class for exciting types"):
  `money`, `timetz`, `interval`, `uuid`, `json`, `jsonb`, `xml`, `inet`, `cidr`, `macaddr`, ranges, and arrays of built-in types.
- User-defined types (enums, composites, arrays of them, extension types such as `geometry`) → `pq_vctr`;
  the storage follows open question 9.
- `bytea` → `blob::blob`, created lazily per element: unescaped with `PQunescapeBytea()` for text results, copied for binary results.
- `void` → `blob::blob` of `NULL` entries, as today.
- Built-in OIDs that are in neither table (for example `tsvector`, `pg_lsn`) → unknown: `blob::blob` of the text bytes,
  with the `pq_vctr` classes.

With `type_mapping = "legacy"`, every type maps as described in "Current fetch path", including `pq_<typname>` character columns
(with names from the refreshed cache).

### Expected differences between the type mappings

The new mapping changes results on purpose; tests compare against these lists.

- `oid`, `xid`, `cid`: integer → double.
- `int8`: `integer64` → double, unless `bigint` was set explicitly.
- `money`: double (often `NA` or wrong today) → `pq_money` over character.
- `timetz`: `hms` → `pq_timetz` over character.
- `interval`, `uuid`: plain character → `pq_interval`, `pq_uuid` over character.
- `json`, `jsonb`, arrays, enums, and other user-defined types:
  `pq_<typname>` character → `pq_<typname>`, `pq_<kind>`, `pq_vctr` classes, over the storage of open question 9.
- Built-in types not in any table: `pq_<typname>` character → blob with `pq_vctr` classes.
- A binary-result column whose execution type differs from its description and has no binary decoder
  (the legacy error from phase 5, the v2 blob from phase 6):
  an error in the legacy mapping → a blob with `pq_format = "binary"` in v2, whatever its OID.

### Materialization and memory

- A column is materialized when R asks for its writable or full data pointer, or sets an element:
  most vectorized arithmetic, `.Call()` into C code that uses `INTEGER()` or `REAL()`, `order()`, data.table or dplyr internals.
  Printing, `head()`, `[[`, `sum()`, and attribute changes do not materialize.
- Until all instances that reference a chunk are garbage collected, the whole chunk stays alive, even for materialized columns.
  This is the accepted "double memory storage".
  A single column kept alive (for example `df$id` stored somewhere) keeps the whole chunk alive.
- Nothing is materialized by `dbFetch()` itself, except `timestamp` columns (R post-processing)
  and list columns on R < 4.3.0.

Expected sizes per cell (estimates, to be confirmed by benchmarks):

- Fixed cost per column: the first data block (4 KiB, or less if sized from a small `remaining()`),
  for the offsets layout also the first index block (256 entries, 2 KiB), the null bitmap, and a few R vector headers,
  so about 5 to 7 KiB per column for a tiny result, for example up to about 0.7 MB for a one-row fetch of 100 columns.
- Dense layout: one bit of null flag plus the stored width, with no offset and no terminator.
  - Binary results store the wire width: `bool` 1 byte, `int2` 2, `int4`, `float4`, and `date` 4,
    `int8`, `float8`, `time`, and the timestamps 8, `timetz` 12,
    `uuid` 16 (versus a pointer plus a `CHARSXP` of the 36-character text).
  - Text results store the R width: `bool`, `int2`, `int4` 4 bytes; `oid` 4 (legacy) or 8 (v2);
    `float4`, `float8`, legacy `money`, `date`, and the time types (legacy `timetz` included) 8,
    the same as the R vector they become.
  - `int8` is stored in 8 bytes in either format, whatever its R type;
    with `bigint = "integer"` it becomes a 4-byte R integer when materialized.
- Offsets layout (variable-width types, text `uuid`, and text `timetz` in v2): 8 bytes of offset, the bytes plus a NUL terminator,
  one bit of null flag, and up to a quarter block of slack per block.
  - `text`: the string plus 9 bytes, versus a pointer plus a `CHARSXP` (shared for repeated values).
  - `numeric`, in either format: its 8-byte dense double plus the captured bytes in this layout,
    about 20 to 30 bytes per cell for typical values.
- Peak memory for a column of `n` `int4` values:
  - today, finite `n`: one R vector, 4 bytes per cell;
  - today, `n = -1`: chained blocks plus the final copy, up to about 12 bytes per cell;
  - ALTREP, either format: about 4 bytes per cell before materialization and 8 after, until the chunk is collected.
- So the double storage of fixed-width columns costs about as much as today's `n = -1` path,
  and `numeric` costs more because it keeps its text.
  Columns that are never used cost only their captured values.

### R-side post-processing

`dbFetch_PqResult()` must not touch the data of ALTREP columns.

- `convert_bigint()` is skipped in ALTREP mode: the C++ side creates the column in the right type.
- `finalize_types()`: in phases 2 to 4 it still runs on the `conn@typnames` snapshot, and `Duplicate` keeps the columns lazy;
  from phase 5 on, classes are set in C++ when the column is created, and it is skipped.
- `fix_timezone()` only changes the `tzone` attribute for `timestamptz`, which is set in C++.
  It remains for `timestamp` without time zone (materializing), until a later phase.
- Even where R code still sets attributes, `Duplicate` keeps the result lazy.
- `sqlColumnToRownames()` only acts with `row.names = TRUE` or a matching column, as today.
- The ALTREP sink sets the `oids`, `known`, and `without_tz` attributes of the data frame exactly as `PqDataFrameSink` does
  (via `add_oids()`), so the R code that reads and removes them works unchanged.

### The S3 class for exciting types

Exciting types are those that have a meaningful R representation which RPostgres does not want to hard-code
(see open question 2 for the list).
Their columns get the class `c("pq_<typname>", "pq_<kind>", "pq_vctr")`, where `kind` is one of
`enum`, `array`, `range`, `composite`, `json`, `base` (derived from `typtype` and `typcategory`),
and `pq_unresolved` takes the place of `pq_<typname>` and `pq_<kind>` while the OID is not in the cache.

- Storage: an ALTREP vector of the text representation (character or blob, see open question 9).
- Attributes, set when the column is created and valid without a connection:
  - `pq_oid`: the type OID (double);
  - `pq_typname`: the resolved type name, or `NA` when unresolved;
  - `pq_typmod`: the `PQfmod()` value;
  - `pq_elem`: for arrays, the OID and name of the element type;
  - `pq_format`: `"text"` or `"binary"`, the format the column was captured in.
- Generics exported by RPostgres:
  - `pq_text(x)`: the text form of the captured values as a plain character vector, `NA` for SQL `NULL`.
    It also works on any column that is still an RPostgres ALTREP vector, for example an `int8` column fetched as double;
    it fails with a clear message on a plain vector.
    - Columns in the offsets layout captured as text return the captured bytes as text, unchanged.
    - `numeric` returns its captured bytes in either format; binary `numeric` digits are formatted exactly.
    - Other columns are formatted on the client from the stored value:
      `bool`, `int2`, `int4`, `int8`, `oid` (as the server formats them, in v2),
      `float4`, `float8` (shortest round-trip form, which can differ from the server's text, for example under `extra_float_digits`),
      `date`, `time`, `timestamp`, `timestamptz` (ISO 8601, `timestamptz` in UTC, while the server's text follows the session's
      `DateStyle` and `TimeZone`), `uuid` and `timetz` (as the server formats them), `jsonb` (without its version byte),
      and binary `bytea` (`\x` hex, as the server's default `bytea_output`).
    - Types without a formatter fail with a clear message.
    - In the legacy mapping, the stored value of a text-decoded column is lossy where today's decoding still is
      after phase 1, which carries #660's date and timestamp parsers:
      `oid` values above 2^31 - 1, which wrap or saturate as today on each platform.
      `pq_text()` then formats the lossy value, so its output is exact only where the stored value is.
  - `pq_raw(x)`: the captured bytes as a `blob::blob`, `NULL` entries for SQL `NULL`.
    The returned blob carries the `pq_format` attribute itself, so the format is known for plain columns too,
    such as `int4` or `bytea`, which have no `pq_vctr` class.
    - It is defined for columns in the offsets layout and for dense columns of binary results;
      for dense columns of text results it fails, because their text was not kept (open question 14), except for `numeric`.
    - The format, and therefore `pq_raw()`, depends on the other columns of the query, since the format is chosen per result:
      a `bytea` column gives `\x` hex text when another column forces a text result, and the raw bytes in a binary result.
  - `pq_type(x)`: a one-row data frame with `oid`, `typname`, `typtype`, `typcategory`, `elem`.
  - `pq_convert(x, ...)`: S3 generic that dispatches on the class vector; the default returns `x` unchanged.
    Methods provided by RPostgres:
    - `pq_convert.pq_enum()`: plain character, or factor with levels from `pg_enum` given a `conn` argument;
    - `pq_convert.pq_array()`: a list of vectors, parsing one-dimensional array literals and converting the elements
      with the element type's mapping; multi-dimensional arrays become lists of arrays;
    - `pq_convert.pq_json()`: plain character with class `json` if jsonlite is installed, else plain character.
  - Helpers for conversion after fetching: `pq_as_integer64(x)` reads the captured `int64` values of an `int8` column directly.
  - Other packages add methods for their types, for example `pq_convert.pq_geometry()` in sf,
    which reads `pq_text()` as hex EWKB; this provides the hook #132 asked for.
- vctrs integration, registered conditionally when vctrs is loaded (vctrs stays in Suggests):
  `vec_ptype2()` and `vec_cast()` between `pq_vctr` over character and character, so that `vec_c()` and `bind_rows()` work (#455).
- `[`, `format()`, `print()`, and `as.character()` methods keep the class and attributes or return text as appropriate.

### Interaction with `bigint`

See open question 1 for the alternatives.

- Legacy mode (`altrep = FALSE`, or `type_mapping = "legacy"`): unchanged, `bigint` defaults to `"integer64"`.
- New mapping: `int8` becomes double unless `bigint` was passed explicitly to `dbConnect()`.
  - Exact values remain available from the chunk with `pq_text()` or `pq_as_integer64()`, as long as the column is not copied.
  - `dbFetch()` warns once per column when values outside ±2^53 lost precision (checked while copying).
- An explicit `bigint` is honored, and the column is created in that type directly:
  - `"integer64"`: double storage holding `int64_t` bits, class `integer64`;
  - `"integer"`: integer, `NA` for values outside the 32-bit range, with one warning per column from `dbFetch()` (new mapping only);
  - `"numeric"`: double, like the default;
  - `"character"`: character, formatted from the `int64` value, which matches the server's text for `int8`.
- The `bigint` value is fixed per connection, so a column's type never changes between `dbFetch()` calls of one result.
  There is no per-query or per-fetch `bigint` argument.

### `dbColumnInfo()`

- Reports the same names and OIDs as today, plus `.typname` from the C++ cache (no more `NA` for types resolved by a refresh).
- `type` reports the R storage type that `dbFetch()` will produce, honoring `bigint` and `type_mapping`.
- A new `.class` column reports the first element of the class vector (`integer64`, `Date`, `pq_mood`, ...).

### `dbBind()` and prepared statements

- Parameters only affect execution; result handling is the same.
- With several parameter groups, rows from consecutive executions go into the same chunk,
  exactly like they go into the same data frame today.
- The catalog lookup on a miss re-prepares the unnamed statement before the first execution (see "Type cache and resolution"),
  so all groups execute the user's statement.
- Type information comes from the first result of the execution, so #539 is subsumed.
  If #539 lands first, this design builds on it.

### `immediate = TRUE`

- Uses `PQsendQuery()`, so there is no prepare-time description; types come from the first result.
- Multiple statements still require identical column names and OIDs across queries.
- A user-defined type that is not in the cache is unresolved for the query that first sees it:
  the column has the user-defined storage and the classes `pq_unresolved` and `pq_vctr`, with `pq_oid` set.
  The next query after the refresh gets `pq_<typname>` and `pq_<kind>` with the same storage.

### `dbClearResult()`, `dbDisconnect()`, and lifetime

- ALTREP columns stay valid after `dbClearResult()`, after `dbDisconnect()`, and after the connection is garbage collected.
  - The chunk holds no reference to `PqResultImpl`, `DbConnection`, or `PGconn`.
  - Type descriptors are copied into the chunk at freeze time.
  - `pq_convert()` methods that need the database (enum levels) take an explicit `conn` argument and fail clearly without it.
- `dbClearResult()` releases the `PqResultImpl` and any carry-over rows, but not chunks returned by earlier fetches.

### Serialization

- `Serialized_state` is not defined, so `saveRDS()` and `serialize()` should write the column as an ordinary vector,
  readable without RPostgres being installed, as today.
  We expect R to read the column through `Elt`, `Get_region`, or the data pointer while writing, possibly materializing it;
  the tests check the round trip and the materialization state.
- The S3 class and attributes of exciting types are serialized as usual and need RPostgres only for methods.

## R version requirement

- ALTREP exists since R 3.5.0, with integer, real, and string classes.
- The logical and raw classes appear later (R 3.6.0 according to our reading, to be confirmed against `R_ext/Altrep.h` in phase 2).
- ALTREP list (`VECSXP`) classes need R 4.3.0 (R's NEWS: "ALTREP now supports VECSXP vectors").
- `DESCRIPTION` says `R (>= 3.1.0)`, which no longer reflects what is tested.
- Proposed: require R ≥ 3.6.0, and use `#if R_VERSION >= R_Version(4, 3, 0)` for lazy list columns,
  falling back to eager materialization of list columns on older R (see open question 3).

## Performance expectations

All of these are expectations to be checked by the benchmarks.

- `dbFetch()` time drops to network transfer, the per-row `PQgetResult()`, and a copy per cell,
  plus one decode per fixed-width text cell (open question 14);
  the creation of R objects (strings, blobs, materialized vectors) is deferred.
  - Largest gain: wide results where only a few columns are used, and `n = Inf` fetches
    that are immediately filtered or summarized by code that uses `Elt` or `Get_region`.
  - Single-row mode stays the bottleneck on libpq < 17; chunked rows mode should give a measurable speedup on top.
- Full materialization of a dense column is a copy for text results (already decoded), except for `int8`,
  which is converted to its `bigint` target per value, and a byte swap and conversion per value for binary results;
  strings and blobs cost the same as today.
- #667's benchmark measured binary faster than text for `timestamptz`, `float8`, `int8`, and `bytea`,
  and no different for `int4`, `date`, and `bool` (see "Text versus binary format");
  on the ALTREP path, fixed-width text columns are parsed once, at copy, so the difference shows up in `dbFetch()` time.
- No change for `dbExecute()` and statements without a result.

### Tests

- With `altrep = TRUE, type_mapping = "legacy"`, the existing test suite and the DBItest specs pass unchanged,
  and every built-in type gives values and classes identical to `altrep = FALSE` (`expect_identical()`).
  This is the claim of identity; it does not extend to the new type mapping,
  and it compares runs in the same result format:
  until phase 2b, against `altrep = FALSE` with binary turned off by #667's connection argument (ALTREP results are text then);
  from phase 2b, in both formats, text against text and binary against binary.
- With `type_mapping = "v2"`, the DBItest specs pass, and the type tests check exactly the differences listed in
  "Expected differences between the type mappings".
- New tests in `tests/testthat/test-altrep.R`:
  - columns are ALTREP after `dbFetch()` (via a test-only C++ helper) and not materialized;
  - `x[[i]]`, `head()`, `x[1:3]`, `sum()`, `print()`, `class<-`, and `unclass()` do not materialize; `x[1] <- `, `.Call()` users do;
  - `No_NA` and sortedness are not trusted after writing through a writable pointer;
  - string columns partly filled by `Elt` and then materialized hold all values;
  - columns stay valid after `dbClearResult()`, `dbDisconnect()`, and `gc()`, including under `gctorture()` for a small result;
  - `saveRDS()` in one process and `readRDS()` in a fresh `callr` process without RPostgres loaded;
  - `n = 0`, `n = 1`, `n = 5` repeated, `n = Inf`, all-`NULL` columns, zero-column statements;
  - with `type_mapping = "v2"`, warnings for `int8` precision loss and `bigint = "integer"` overflow come from `dbFetch()`,
    also under `options(warn = 2)`; with `"legacy"`, there are none, as today;
  - `anyNA()` is `TRUE` for a column holding `'NaN'::float8`, for `bigint = "integer"` overflow, and for SQL `NULL`,
    and `FALSE` for a column without any of them;
  - `int4` -2147483648 gives `NA` with `anyNA()` true; `oid` 2147483648 gives, with the legacy mapping,
    what `atoi()` gives on the platform (`NA` on Linux and macOS, 2147483647 on Windows),
    and 2147483648 (double) with the new one, in both `altrep` modes where applicable;
  - parameter groups with `dbBind()`, multi-statement `immediate = TRUE`;
  - `dbBind()` with several groups on a query whose result uses a type created after `dbConnect()`,
    which exercises the catalog lookup and the re-prepared unnamed statement;
  - the same type with `immediate = TRUE`: unresolved first, resolved on the next query, same storage both times;
  - a type miss inside an aborted transaction leaves the column unresolved and does not fail;
  - interrupts during the drain (`test-checkInterrupts.R` extended) leave no live chunk after `gc()`;
  - the same queries in text and binary results give identical values,
    except for the accepted differences listed in binary-transport.md under "Behavior changes users would see" (#667),
    and `pq_raw()` of a `bytea` column gives `\x` hex text or raw bytes depending on the result format;
  - `pq_text()` of `numeric` returns the captured digits, and `pq_as_integer64()` returns exact `int8` values in both formats;
  - binary `timetz` formats like the server's text;
  - an execution type that differs from the description gives the documented error in the legacy mapping (from phase 5)
    and a blob with `pq_format = "binary"` in v2 (from phase 6);
  - legacy `money` warnings are identical to today's;
  - the regressions from #509, #455, #444, and #526.
- Chunked rows mode and single-row mode produce identical results, tested where libpq ≥ 17 is available in CI.

### Benchmarks

A script under `design/bench/` (not built into the package) with `bench::mark()` against a local server:

- `generate_series()` tables of 10^4, 10^6, and 10^7 rows with integer, bigint, double, text, timestamp, and bytea columns;
- measured: `dbFetch()` time, time to first full materialization, R allocations, `gc()` memory, and peak process RSS;
- a loop of large fetches whose results are dropped, to check that memory stays bounded;
- compared: `main`, the ALTREP mode with single-row mode, and the ALTREP mode with chunked rows mode,
  each with text and binary results, reusing the setup of #667's benchmark
  (https://github.com/r-dbi/RPostgres/pull/667#issuecomment-7259039998) where possible.

## Implementation plan

Each phase is one pull request.
ALTREP and the new type mapping stay behind the opt-in switches until the last phase;
two phases also change the default path on purpose: phase 5 (if open question 13 is answered as recommended)
and phase 7 (chunked rows mode for every sink, with unchanged results).
The parallel native Arrow effort is expected to touch the same fetch path:
`PqResultImpl.cpp/.h`, `PqDataFrame.cpp/.h`, `PqColumnDataSource.cpp/.h`, `result.cpp`, and `R/dbFetch_PqResult.R`.
Later phases add new files instead of editing these where possible.

- Phase 0: row sink, **done by the Arrow effort** in #638.
  - Provides `src/PqRowSink.h`, `PqResultImpl::fetch_into(PqRowSink&)`, `PqDataFrameSink`,
    and the type modifiers in `_cache` that `begin()` passes on; behavior-neutral, on branch `claude/fetch-row-sink` off `main`.
  - Touches `src/PqResultImpl.cpp/.h`, `src/PqDataFrame.cpp/.h`, `src/DbDataFrame.cpp`, `src/PqColumnDataSource.cpp/.h`,
    `src/PqResultSource.h`, `src/CMakeLists.txt`, `tests/testthat/test-immediate.R`; adds `src/PqRowSink.h`.
- Phase 1: shared decoders, **owned by the binary transport effort** (#667, its phase 1).
  - Decoders take `(format, bytes, len)`, with text and binary variants side by side, return a status, and never warn;
    they are resolved per column in `begin()`.
  - Starts after #659 and #660 merge and carries their parsers; the text variants are behavior-neutral.
  - Touches `src/PqColumnDataSource.cpp/.h` and adds the decoder files, as #667 chooses.
- #667's phase 2 (binary switch) adds the result format to `_cache` and the `formats` argument of `begin()`,
  and updates the signatures of the sinks that exist then; it is not an ALTREP phase.
- Phase 2: chunk and numeric ALTREP columns, ALTREP's first own phase, built on phase 1.
  - Text results only: the ALTREP sink overrides whichever `begin()` is on `main`,
    and connections with `altrep = TRUE` force text results (see "Row sink").
  - The chunk owner with R-owned blocks in both layouts (dense for fixed-width columns decoded at copy, offsets otherwise),
    the ALTREP sink, the view, and the integer, real, and logical classes
    for `int2`, `int4`, `oid`, `int8`, `float4`, `float8`, `numeric`, `bool`, and legacy `money`;
    all other columns are materialized eagerly from the chunk at freeze time with the phase 1 decoders.
  - The `altrep` switch (with `type_mapping = "legacy"` only), `bigint` handled in C++
    (`int8` decoded to `int64` and converted to double, integer, or `integer64`), copy-time `No_NA` and decoder-failure counts.
  - Phases 2 to 4 keep R's `finalize_types()` on the `conn@typnames` snapshot until phase 5.
  - Adds `src/PqChunk.cpp/.h`, `src/PqAltrep.cpp/.h`, `src/PqAltrepSink.cpp/.h`;
    touches `src/result.cpp`, `src/cpp11.cpp` and `R/cpp11.R` (generated), `R/dbConnect_PqDriver.R`, `R/PqConnection.R`,
    `R/dbFetch_PqResult.R`, `R/dbSendQuery_PqConnection.R`, `DESCRIPTION`.
- Phase 2b: binary results; depends on both ALTREP phase 2 and #667's phase 2.
  - Lifts the text-only restriction for `altrep = TRUE` connections.
  - The ALTREP sink overrides the five-argument `begin()`, stores binary fixed-width columns densely as received
    (with the `PQgetlength()` check), stores binary variable-width cells (raw `bytea`) in the offsets layout,
    decodes binary `numeric` in `append()` into its dense double (keeping the captured bytes),
    and converts per element with a byte swap.
  - Its own tests: every type identical between text and binary results, in both mappings, including the `NA` rules,
    except for the accepted differences in binary-transport.md's "Behavior changes users would see" (#667).
  - Touches `src/PqChunk.cpp/.h`, `src/PqAltrep.cpp`, `src/PqAltrepSink.cpp/.h`.
- Phase 3: strings.
  - The string class with lazy, per-instance fill; text-like types and `bigint = "character"` (formatted from `int64`).
  - Touches `src/PqAltrep.cpp/.h`, `src/PqAltrepSink.cpp`.
- Phase 4: dates and times.
  - `date`, `time`, legacy `timetz` (seconds, offset dropped), `timestamptz` lazy with classes and `tzone` set in C++;
    `timestamp` lazy, with R post-processing kept.
  - Dense binary `date`, `time`, `timestamp`, `timestamptz` columns convert per element from the 2000-01-01 epoch,
    and binary legacy `timetz` (12 bytes) drops the offset and converts its microseconds to seconds;
    text results are decoded at copy (phase 2).
    If phase 2b lands before phase 4, phase 4 implements the binary conversion; otherwise phase 2b does.
  - Touches `src/PqAltrep.cpp`, `src/PqAltrepSink.cpp`, `R/PqResult.R`.
- Phase 5: type cache and resolution.
  - The C++ type cache, refresh on miss with re-preparing the unnamed statement (#509), deferred refresh for `immediate = TRUE`,
    types from the execution result (#539, #526), which needs `_cache::set()` to re-fill from the first execution result.
  - Scope on the default path (`altrep = FALSE`) follows open question 13.
  - Touches `src/DbConnection.cpp/.h`, `src/connection.cpp`, `src/PqResultImpl.cpp/.h` (cache, prepare, and `fetch_into()`),
    `R/dbConnect_PqDriver.R`, `R/PqResult.R`, `R/dbColumnInfo_PqResult.R`, `NEWS.md`.
  - The legacy error for a binary-result column whose execution type differs from its description and has no binary decoder,
    with its own message (see "Text versus binary format"),
    tested in both `altrep` modes if open question 13 is answered yes, otherwise with `altrep = TRUE` only.
- Phase 6: the new type mapping and exciting types.
  - `type_mapping = "v2"`; `bytea` and unknown types as lazy lists on R ≥ 4.3.0;
    `oid` as double; the binary-to-text formatter for `timetz` with `pq_timetz`;
    the blob fallback for execution types without a binary decoder;
    the `pq_vctr` class family, `pq_text()`, `pq_raw()`, `pq_type()`, `pq_convert()` and its methods,
    `pq_as_integer64()`; conditional vctrs methods; documentation.
  - Adds `R/pq_vctr.R`, `R/pq_convert.R`; touches `src/PqAltrep.cpp`, `src/PqAltrepSink.cpp`, `NAMESPACE`, `DESCRIPTION`.
- Phase 7: chunked rows mode.
  - Build-time detection, the fixed chunk size, the amended `append(res, first_row, n_rows)` contract agreed with the Arrow effort,
    with `fetch_into()` owning partly consumed results; every sink adapted, the Arrow sink included,
    or chunked rows mode stays off until it is; the legacy column sources read the current row instead of row 0;
    the benchmark script, and a CI job with libpq ≥ 17; `configure` requires libpq 9.2.
  - Touches `configure`, `configure.win`, `src/Makevars.in`, `src/Makevars.win`, `src/PqRowSink.h`, `src/PqResultImpl.cpp/.h`,
    `src/PqDataFrame.cpp/.h`, `src/PqColumnDataSource.cpp/.h`, `src/PqResultSource.cpp/.h`, `src/PqAltrepSink.cpp`,
    and the Arrow sink's files.
- Phase 8: default switch.
  - Flip the defaults after a reverse dependency check, deprecate the legacy mode, and update `NEWS.md`.
  - Removing `DbDataFrame`, `DbColumn*`, and `PqColumnDataSource*` is a separate decision after a release cycle.

## What this design fixes and what it does not

- Fixes:
  - #509: types created after `dbConnect()` are resolved on a cache miss (prepared queries),
    or from the next query on (`immediate = TRUE`).
  - #455, in part: enums get a common superclass, vctrs methods, and `pq_convert()` to character or factor.
    They are not plain character by default (see open question 2).
  - #444: arrays get `pq_convert()` to a list of typed vectors.
  - The hook asked for in #132: `pq_convert()` methods plus `pq_text()` and `pq_raw()` and the OID.
  - The need behind #182, in the way its closing comment suggests: conversion after fetching, from the captured bytes.
  - #539 and #526: result types are taken from the execution, not from the prepare-time description.
  - Silent overflow of `oid` values and the broken parsing of `money`.
- Does not fix:
  - Binary results themselves, which #667 provides; this design only stores them.
    Extension types such as PostGIS `geometry` stay text, because they have no binary decoder.
  - Composite (`record`) types into nested data frames; they get the class and text access only.
  - The time zone handling of `timestamp` without time zone, which still materializes in R.
  - Multi-statement `immediate = TRUE` queries with different column types.
  - Writing: `dbWriteTable()`, `dbAppendTable()`, and `dbBind()` encoding are unchanged.

## Open questions

Each question lists the alternatives, the recommended one first, and says where an option departs from the request.

1. How is `int8` represented, given the existing `bigint` argument?
   - (recommended) In the new mapping, `int8` becomes double by default;
     exact values stay available from the captured bytes with `pq_text()` or `pq_as_integer64()` (conversion after fetching),
     and `dbFetch()` warns when values beyond ±2^53 lost precision.
     A `bigint` passed explicitly to `dbConnect()` is still honored; the legacy path is unchanged.
     This matches the request ("doubles for larger") and the closing comment of #182.
     It departs from today's default for users who switch to the new mapping without setting `bigint`.
   - Keep `integer64` as the default, as today, implemented in C++ at column creation.
     This departs from the request, which asks for doubles for types wider than 32 bits.
   - Choose the type per chunk from the values ("whatever fits"): integer if all fit, else double, else `integer64`.
     This reads the request literally per value, but a column's type would change between `dbFetch()` calls of one result,
     so it is not recommended.
2. Which types count as "exciting" and get the `pq_vctr` class?
   - (recommended) A static list of built-in types (`money`, `timetz`, `interval`, `uuid`, `json`, `jsonb`, `xml`, network types,
     ranges, arrays of built-in types) plus every user-defined type (enums, composites, their arrays, extension types);
     built-in OIDs in neither table are "unknown" and become blobs.
     This follows the request; enums stay classed rather than plain character (#455 asks for plain character).
   - Exciting types are only enums, arrays, JSON, `uuid`, `interval`;
     everything else, including extension types, becomes a blob with the class.
   - Only enums and arrays; everything else keeps today's `pq_<typname>` character columns.
     This departs from the request for unknown types.
   - Enums as plain character, with the type available through `dbColumnInfo()` only.
     This departs from the request, which gives exciting types an S3 class, but it is what #455 asks for.
3. Which R version is required?
   - (recommended) R ≥ 3.6.0 for the package, lazy list columns on R ≥ 4.3.0 only, eager list columns before.
     This departs from the request only in that list columns are not lazy on old R.
   - R ≥ 4.3.0, which makes every column type lazy and removes the fallback code.
   - Keep R ≥ 3.1.0 and compile the ALTREP code only on R ≥ 3.5.0, keeping the legacy path for older R.
     This departs from the request on R < 3.5.0, where no column is ALTREP.
4. How is `numeric` (decimal) represented?
   - (recommended) Double, as today; exact values are available from the captured bytes with `pq_text()`
     while the column is an RPostgres ALTREP vector.
     This follows "whatever type is necessary to fit" only approximately, because doubles do not fit every decimal exactly.
   - Use `PQfmod()`: integer for `numeric(p, 0)` with `p <= 9`, double otherwise; this changes the type of existing columns.
   - An exciting type with class `pq_numeric` over double storage; risky because arithmetic keeps the class.
   - Character, always exact, but breaks most existing code.
     This departs from the request, which asks for numbers to be stored as numbers.
5. Is ALTREP opt-in first or the default right away?
   - (recommended) Opt-in through a connection argument `dbConnect(altrep = TRUE)`, also settable with an option,
     for phases 2 to 7, then the default in phase 8, after a reverse dependency check.
     This departs from the request, which describes ALTREP as the behavior, only in timing.
   - Default from phase 2, with the legacy path as opt-out.
   - Opt-in per fetch only (`dbFetch(altrep = TRUE)`), never per connection.
6. Do the type mapping changes get their own switch, separate from laziness?
   - (recommended) Yes: `type_mapping = c("legacy", "v2")` on `dbConnect()`, defaulting to `"v2"` when `altrep = TRUE`
     and to `"legacy"` otherwise.
     Laziness can then be tested for identity against today's results, and users can adopt laziness without type changes.
     The default combination matches the request.
   - One switch: `altrep = TRUE` always implies the new mapping.
     Simpler for users, but identity tests are impossible and every ALTREP bug looks like a type change.
   - New mapping independent of ALTREP and on by default immediately; this is a breaking change outside the scope of the request.
7. How does R's garbage collector see chunk memory?
   - (recommended) All chunk memory (blocks, indices, metadata) lives in R vectors owned by one R list,
     referenced from the `data1` view of every column; no external pointer or C finalizer is needed.
     R counts it toward its heap, so a loop of large queries triggers collections and memory stays bounded;
     an interrupted fetch leaves only collectable R objects.
   - `malloc()`-ed buffers behind an external pointer, which are invisible to the collector;
     a loop of large queries can grow memory until an unrelated collection happens.
     A heuristic `R_gc()` call after large fetches would mitigate it at a cost in time.
   - Keep the `PGresult`s themselves (only viable in chunked rows mode), with the same visibility problem as `malloc()`.
8. Does the chunk copy cell bytes or keep `PGresult`s?
   - (recommended) Copy into R-owned blocks; the sink never keeps a `PGresult`.
     Required for single-row mode, consistent with the sink contract, and visible to the garbage collector.
     Fixed-width columns are stored densely at native width, as received in binary results (#667)
     and decoded in text results (open question 14), so the copy is about as small as the values themselves.
     In chunked rows mode only `fetch_into()` keeps the one partly consumed `PGresult` (see "Draining libpq").
     It departs from the wording "holds whatever libpq returns" in that the bytes are held in a copy,
     and fixed-width text cells are held decoded (open question 14).
   - Keep `PGresult`s when chunked rows mode is available and copy only in single-row mode, avoiding one copy on libpq ≥ 17;
     this needs a change of the sink contract.
9. Which storage do user-defined types get, so that it does not change once an `immediate = TRUE` type is resolved?
   - (recommended) Storage depends on the OID only: every user-defined OID gets character storage with the `pq_vctr` classes,
     resolved or not; resolution only adds `pq_<typname>` and `pq_<kind>`.
     Domains are not affected, because the server reports their base type.
     These types have no binary decoder, so their results are text (#667) and their captured bytes are text,
     with one exception (the legacy error from phase 5, the v2 blob from phase 6):
     in v2, a column of a binary result whose execution type differs from its description
     and has no binary decoder is stored as a blob with `pq_format = "binary"`, whatever its OID.
     This departs from the request in that unknown user-defined types are character, not blobs;
     blobs remain for `bytea` and for built-in types without a mapping.
   - Same rule, with blob storage for every user-defined OID.
     This matches the request literally, but enums and arrays print as blobs until `pq_convert()` is called (#455 gets worse).
   - Storage follows resolution: blob while unresolved, the mapped storage once resolved.
     The first `immediate = TRUE` query after creating a type returns a different type than the next one.
   - For single-statement `immediate = TRUE` queries with an unknown OID, describe the statement first to resolve types.
     This adds round trips and defeats the purpose of `immediate = TRUE` with poolers.
10. How does the catalog lookup on a miss avoid destroying the prepared statement?
    - (recommended) Run the lookup, then prepare the user query as the unnamed statement `""` again and compare the description;
      two extra round trips, only on a miss, and no named statements that could clash with connection poolers.
    - Prepare the lookup as a named statement (for example `rpostgres_typlookup`) and execute it with `PQexecPrepared()`.
      This keeps `""` intact, but the named statement must be created once per connection,
      and named statements do not survive transaction-mode poolers.
    - Prepare every user query under a name instead of `""`, and deallocate it in `dbClearResult()`.
      This changes the behavior for all queries and interacts with poolers.
11. When are columns materialized, and how long does the captured data live?
    - (recommended) Materialize a column on `Dataptr` or `Set_elt` only;
      keep the chunk until all instances that reference it are garbage collected, accepting double memory as the request does.
    - Additionally free a column's blocks as soon as every instance of it is materialized, which removes the double storage
      at the cost of per-column bookkeeping; a follow-up if benchmarks show the need.
    - Materialize all columns when the result is cleared, so that chunks never outlive the result.
      This gives up laziness for the common `dbGetQuery()` case and departs from the request.
12. Do unknown types become `blob::blob` or a plain list of raw vectors?
    - (recommended) `blob::blob` with the `pq_vctr` classes in front, since blob is already imported,
      prints well, and works with vctrs.
      The blob holds the bytes as captured; because unknown types force a text result (#667), these are text bytes,
      except for the v2 blob from phase 6 (an execution type without a binary decoder in a binary result),
      which holds binary bytes; the `pq_format` attribute tells them apart.
    - A plain list of raw vectors with only the `pq_vctr` classes, which avoids depending on blob's internals for ALTREP lists.
    - Character storage of the text output for unknown types, as today; this departs from the request.
13. Do the C++ type cache and the refresh on a miss (phase 5) also apply to the default path, `altrep = FALSE`?
    - (recommended) Yes: fix #509 on the default path deliberately in phase 5, with a `NEWS.md` entry.
      Legacy users see `pq_<typname>` instead of `pq_NA` for types created after `dbConnect()`,
      and only a cache miss costs the extra round trips of open question 10.
      This goes beyond the request, which is about the ALTREP path, and changes classes on the default path.
    - No: gate the refresh and the C++ lookup on `altrep = TRUE`, and keep the legacy path on the `conn@typnames` snapshot.
      The default path stays exactly as today, including the `pq_NA` bug, until the default switch in phase 8.
      This follows the request's scope strictly, at the cost of two code paths for type lookup.
14. Are fixed-width text columns decoded into native form at copy time?
    - (recommended) Yes: `append()` decodes each fixed-width cell of a text result once and stores the value in the dense layout,
      like a binary result.
      There is one parse per cell, `No_NA` is accurate, decoder failures and range warnings come from `dbFetch()`,
      and the memory figures of text results are close to those of binary results
      (the same for `int4`, `int8`, `float8`, `time`, and the timestamps;
      larger for `bool`, `int2`, `float4`, `date`, and v2 `oid`, which are stored at R's width;
      smaller for legacy `timetz`, 8 bytes in text against 12 in binary).
      The text bytes are kept only where the exactness of `pq_text()` needs them (`numeric`).
      This departs from "holds whatever libpq returns" in that these text cells are held decoded,
      and parsing is not deferred for them; the creation of R objects still is.
    - No: keep the text bytes in the offsets layout and parse lazily in `Elt` and `Get_region`.
      `No_NA` then reports "unknown" (0) for text numeric columns,
      and the warnings that need values (`bigint` range, `money` failures) require one extra pass in `dbFetch()`
      over the affected columns only.
      Parsing is deferred as the request implies, at the cost of parsing twice for warned columns and of 16 to 20 bytes per `int4` cell.

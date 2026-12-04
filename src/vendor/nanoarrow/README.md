# Vendored nanoarrow

`nanoarrow.c`, `nanoarrow.h` and `nanoarrow.hpp` are the bundled sources of the Apache Arrow nanoarrow library, version 0.9.0,
copied from the `src/` directory of the nanoarrow R package's CRAN sources (`nanoarrow_0.9.0.tar.gz`).
`LICENSE.txt` and `NOTICE.txt` are the files of the same name from the nanoarrow release tag `apache-arrow-nanoarrow-0.9.0`.

The single delta is the line `#define NANOARROW_NAMESPACE RPostgres` in `nanoarrow.h` (upstream: `RPkg`), marked there with a comment,
which prefixes the library's symbols so that they cannot collide with the copy inside the nanoarrow package, arrow's, or another package's.
`-DNANOARROW_DLL=` in `src/Makevars.in` and `src/Makevars.win` additionally keeps them out of the shared object's exports.
Copies of `LICENSE.txt` and `NOTICE.txt` are installed from `inst/licenses/`, and `inst/COPYRIGHTS` describes the bundled code.

To update, from the package root:

1. Download the CRAN sources of the new nanoarrow version and unpack them into a temporary directory,
   with `tmp=$(mktemp -d)` and `tar -xzf nanoarrow_X.Y.Z.tar.gz -C "$tmp"`,
   then copy `src/nanoarrow.c`, `src/nanoarrow.h` and `src/nanoarrow.hpp` from `"$tmp/nanoarrow/"` over these files.
2. Set the namespace line in `nanoarrow.h` back to `#define NANOARROW_NAMESPACE RPostgres  // Changed by RPostgres from RPkg, see README.md`.
3. Copy `LICENSE.txt` and `NOTICE.txt` from the release tag `apache-arrow-nanoarrow-X.Y.Z` here,
   and also to `inst/licenses/nanoarrow-LICENSE.txt` and `inst/licenses/nanoarrow-NOTICE.txt`;
   update the version here and in `inst/COPYRIGHTS`, and the NOTICE quoted there if it changed.
4. Check the delta: `for f in nanoarrow.c nanoarrow.h nanoarrow.hpp; do diff "$tmp/nanoarrow/src/$f" "src/vendor/nanoarrow/$f"; done`
   must print only the namespace line of `nanoarrow.h`,
   and `for f in LICENSE NOTICE; do diff "src/vendor/nanoarrow/$f.txt" "inst/licenses/nanoarrow-$f.txt"; done` must print nothing.
5. Rebuild, and check that `nm -D --defined-only src/RPostgres.so | grep -i arrow` prints nothing.

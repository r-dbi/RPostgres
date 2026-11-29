target_include_directories(RPostgres PUBLIC
    "/usr/include/postgresql"
    "vendor"
)

target_compile_definitions(RPostgres PUBLIC
    "RCPP_DEFAULT_INCLUDE_CALL=false"
    "RCPP_USING_UTF8_ERROR_STRING"
    "BOOST_NO_AUTO_PTR"
    "NANOARROW_DLL="
)

# CMakeLists.txt is generated from the top-level sources only,
# so the vendored nanoarrow sources are listed here.
target_sources(RPostgres PRIVATE
    vendor/nanoarrow/nanoarrow.c
    vendor/nanoarrow/nanoarrow.h
    vendor/nanoarrow/nanoarrow.hpp
)

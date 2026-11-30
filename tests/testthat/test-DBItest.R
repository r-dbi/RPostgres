# DBItest needs a live server.
# It runs where the default database is reachable and NOT_CRAN is "true",
# and wherever RPOSTGRES_REQUIRE_SERVER is "true":
# CI sets it after starting a server, so that an unreachable server fails there instead of skipping.
if (
  identical(Sys.getenv("RPOSTGRES_REQUIRE_SERVER"), "true") ||
    (identical(Sys.getenv("NOT_CRAN"), "true") && postgresHasDefault())
) {
  if (rlang::is_installed("DBItest")) {
    DBItest::test_all()
  }
}

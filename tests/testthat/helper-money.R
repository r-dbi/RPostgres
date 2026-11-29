# Connects with lc_monetary set to `locale`,
# skipping the test if the server does not have that locale.
postgres_with_lc_monetary <- function(locale) {
  con <- postgresDefault()
  ok <- tryCatch(
    {
      dbExecute(con, paste0("SET lc_monetary = ", dbQuoteString(con, locale)))
      TRUE
    },
    error = function(e) FALSE
  )
  if (!ok) {
    dbDisconnect(con)
    skip(paste0("lc_monetary = '", locale, "' not available on the server"))
  }
  con
}

# Reads each of `values` as money, one row each.
read_money <- function(con, values) {
  sql <- paste0(
    "SELECT v::money AS m FROM unnest(ARRAY[",
    paste0("'", values, "'::numeric", collapse = ", "),
    "]) WITH ORDINALITY AS t(v, i) ORDER BY i"
  )
  dbGetQuery(con, sql)$m
}

# Restores the host that postgresDefault() remembers when the test ends.
local_default_host <- function(.env = parent.frame()) {
  old <- as.list(the)
  withr::defer(
    {
      rm(list = ls(the), envir = the)
      list2env(old, the)
    },
    envir = .env
  )
}

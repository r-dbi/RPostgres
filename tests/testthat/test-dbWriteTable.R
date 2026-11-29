if (postgresHasDefault()) {
  with_database_connection({
    describe("Writing to the database", {
      test_that("writing to a database table is successful", {
        with_table(con, "beaver2", {
          dbWriteTable(con, "beaver2", beaver2, temporary = TRUE)
          expect_equal(dbReadTable(con, "beaver2"), beaver2)
        })
      })

      test_that("writing to a database table with character features is successful", {
        with_table(con, "iris", {
          iris2 <- transform(iris, Species = as.character(Species))
          dbWriteTable(con, "iris", iris2, temporary = TRUE)
          expect_equal(dbReadTable(con, "iris"), iris2)
        })
      })
    })

    describe("Appending to the database", {
      test_that("append to a database table is successful", {
        with_table(con, "beaver2", {
          dbWriteTable(con, "beaver2", beaver2, temporary = TRUE)
          dbWriteTable(con, "beaver2", beaver2, append = TRUE, temporary = TRUE)
          expect_equal(dbReadTable(con, "beaver2"), rbind(beaver2, beaver2))
        })
      })

      test_that("append to a database table with character features is successful", {
        with_table(con, "iris", {
          iris2 <- transform(iris, Species = as.character(Species))
          dbWriteTable(con, "iris", iris2, temporary = TRUE)
          dbWriteTable(con, "iris", iris2, append = TRUE, temporary = TRUE)
          expect_equal(dbReadTable(con, "iris"), rbind(iris2, iris2))
        })
      })
    })

    describe("Usage of the field.types argument", {
      test_that("New table creation respects the field.types argument", {
        with_table(con, "iris", {
          iris2 <- transform(
            iris,
            Petal.Width = as.integer(Petal.Width),
            Species = as.character(Species)
          )
          field.types <- c(
            "real",
            "double precision",
            "numeric",
            "bigint",
            "text"
          )
          names(field.types) <- names(iris2)

          dbWriteTable(
            con,
            "iris",
            iris2,
            field.types = field.types,
            temporary = TRUE
          )

          iris3 <- transform(
            iris2,
            Petal.Width = bit64::as.integer64(Petal.Width)
          )
          expect_equal(dbReadTable(con, "iris"), iris3)

          # http://stackoverflow.com/questions/2146705/select-datatype-of-the-field-in-postgres
          types <- DBI::dbGetQuery(
            con,
            paste(
              "select column_name, data_type from information_schema.columns ",
              "where table_name = 'iris'"
            )
          )
          expected <- data.frame(
            column_name = colnames(iris2),
            data_type = field.types,
            stringsAsFactors = FALSE
          )
          types <- without_rownames(types[order(types$column_name), ])
          expected <- without_rownames(expected[order(expected$column_name), ])

          expect_equal(types, expected)
        })
      })

      test_that("Appending fails when using the field.types argument", {
        with_table(con, "iris", {
          iris2 <- transform(
            iris,
            Petal.Width = as.integer(Petal.Width),
            Species = as.character(Species)
          )
          field.types <- c(
            "real",
            "double precision",
            "numeric",
            "bigint",
            "text"
          )
          names(field.types) <- names(iris2)

          dbWriteTable(
            con,
            "iris",
            iris2,
            field.types = field.types,
            temporary = TRUE
          )
          expect_error(
            dbWriteTable(
              con,
              "iris",
              iris2,
              field.types = field.types,
              append = TRUE,
              temporary = TRUE
            ),
            "field[.]types"
          )
        })
      })
    })

    describe("Writing to the database with possible numeric precision issues", {
      # reference value
      value <- data.frame(
        x = -0.000064925595060641,
        y = -0.00006492559506064059
      )
      test_that("dbWriteTable(copy = F)", {
        with_table(con, "xy", {
          dbWriteTable(con, name = "xy", value = value, copy = F)
          expect_equal(dbGetQuery(con, "SELECT * FROM xy"), value)
        })
      })

      test_that("dbWriteTable(append = T, copy = F)", {
        with_table(con, "xy", {
          dbExecute(
            con,
            "CREATE TEMPORARY TABLE xy ( x numeric NOT NULL, y numeric NOT NULL);"
          )
          dbWriteTable(con, name = "xy", value = value, append = T, copy = F)
          expect_equal(dbGetQuery(con, "SELECT * FROM xy"), value)
        })
      })

      test_that("dbWriteTable(append = T, copy = T)", {
        with_table(con, "xy", {
          dbExecute(
            con,
            "CREATE TEMPORARY TABLE xy ( x numeric NOT NULL, y numeric NOT NULL);"
          )
          dbWriteTable(con, name = "xy", value = value, append = T, copy = T)
          expect_equal(dbGetQuery(con, "SELECT * FROM xy"), value)
        })
      })

      test_that("dbWriteTable(append = F, copy = T, field.types=NUMERIC)", {
        with_table(con, "xy", {
          dbWriteTable(
            con,
            name = "xy",
            value = value,
            overwrite = F,
            append = F,
            copy = T,
            field.types = c(x = "NUMERIC", y = "NUMERIC")
          )
          expect_equal(dbGetQuery(con, "SELECT * FROM xy"), value)
        })
      })
    })

    describe("Inf values", {
      test_that("Inf values come back correctly", {
        skip_on_cran()

        res <- dbGetQuery(
          con,
          "SELECT '-inf'::float8 AS a, '+inf'::float8 AS b, 'NaN'::float8 AS c, NULL::float8 AS d"
        )
        expect_equal(res$a, -Inf)
        expect_equal(res$b, Inf)
        expect_true(is.nan(res$c))
        expect_true(is.na(res$d))
        expect_false(is.nan(res$d))
      })

      test_that("Inf values are roundtripped correctly", {
        skip_on_cran()

        with_table(con, "xy", {
          data <- data.frame(
            column_1 = c("A", "B", "C"),
            column_2 = c(1, Inf, 3),
            stringsAsFactors = FALSE
          )
          dbWriteTable(con, "xy", data, row.names = FALSE)

          data_out <- dbReadTable(con, "xy")
          expect_equal(data, data_out)
        })
      })
    })

    describe("Name clashes", {
      test_that("Can write to temporary table if permanent table exists (#402)", {
        skip_on_cran()

        dbWriteTable(con, "my_name_clash", data.frame(a = 1), overwrite = TRUE)
        expect_equal(dbReadTable(con, "my_name_clash"), data.frame(a = 1))

        dbWriteTable(
          con,
          "my_name_clash",
          data.frame(b = 2),
          overwrite = TRUE,
          temporary = TRUE
        )
        expect_equal(dbReadTable(con, "my_name_clash"), data.frame(b = 2))

        dbRemoveTable(con, "my_name_clash", temporary = TRUE)
        expect_equal(dbReadTable(con, "my_name_clash"), data.frame(a = 1))

        dbRemoveTable(con, "my_name_clash")
        dbDisconnect(con)
      })
    })
  })
}

test_that("list columns that are not lists of raw are rejected (#648)", {
  skip_if_not(postgresHasDefault())
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  df <- data.frame(id = 1:3)
  df$x <- list(1:2, NULL, c("a", "b"))

  expect_error(
    dbWriteTable(con, "t_list_648", df, temporary = TRUE),
    "Lists must contain raw vectors or NULL"
  )
  expect_false(dbExistsTable(con, "t_list_648"))

  expect_error(
    dbWriteTable(con, "t_list_648", df, temporary = TRUE, copy = FALSE),
    "Lists must contain raw vectors or NULL"
  )
  expect_false(dbExistsTable(con, "t_list_648"))

  dbCreateTable(
    con,
    "t_list_648",
    c(id = "INTEGER", x = "BYTEA"),
    temporary = TRUE
  )
  expect_error(
    dbAppendTable(con, "t_list_648", df),
    "Lists must contain raw vectors or NULL"
  )
  expect_equal(nrow(dbReadTable(con, "t_list_648")), 0L)
})

test_that("lists of raw and blobs are still written as bytea (#648)", {
  skip_if_not(postgresHasDefault())
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  df <- data.frame(id = 1:3)
  df$x <- list(as.raw(1:2), NULL, as.raw(c(0xab, 0xff)))
  df$y <- blob::blob(as.raw(3), NULL, raw(0))

  dbWriteTable(con, "t_raw_648", df, temporary = TRUE)
  out <- dbGetQuery(
    con,
    "SELECT pg_typeof(x)::text AS tx, pg_typeof(y)::text AS ty, x, y FROM t_raw_648 ORDER BY id"
  )
  expect_equal(out$tx, rep("bytea", 3))
  expect_equal(out$ty, rep("bytea", 3))
  expect_equal(as.list(out$x), df$x)
  expect_equal(as.list(out$y), as.list(df$y))
})

test_that("AsIs lists of raw are written as bytea (#648)", {
  skip_if_not(postgresHasDefault())
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  df <- data.frame(id = 1:2)
  df$x <- I(list(as.raw(1:2), NULL))

  dbWriteTable(con, "t_asis_648", df, temporary = TRUE)
  out <- dbGetQuery(
    con,
    "SELECT pg_typeof(x)::text AS tx, x FROM t_asis_648 ORDER BY id"
  )
  expect_equal(out$tx, rep("bytea", 2))
  expect_equal(as.list(out$x), unclass(df$x))
})

test_that("zero-row data frames with a list column create a bytea column (#648)", {
  skip_if_not(postgresHasDefault())
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  df <- data.frame(id = integer())
  df$x <- list()

  dbWriteTable(con, "t_empty_648", df, temporary = TRUE)
  out <- dbGetQuery(
    con,
    "SELECT format_type(atttypid, atttypmod) AS type FROM pg_attribute
     WHERE attrelid = 't_empty_648'::regclass AND attname = 'x'"
  )
  expect_equal(out$type, "bytea")
  expect_equal(nrow(dbReadTable(con, "t_empty_648")), 0L)
})

test_that("rejected list columns leave a user transaction usable (#648)", {
  skip_if_not(postgresHasDefault())
  con <- postgresDefault()
  on.exit(dbDisconnect(con))

  df <- data.frame(id = 1:2)
  df$x <- list(1:2, "a")

  dbBegin(con)
  dbCreateTable(con, "t_tx_ok_648", c(id = "INTEGER"), temporary = TRUE)
  expect_error(
    dbWriteTable(con, "t_tx_648", df, temporary = TRUE),
    "Lists must contain raw vectors or NULL"
  )
  expect_false(dbExistsTable(con, "t_tx_648"))
  expect_true(dbIsValid(con))
  dbAppendTable(con, "t_tx_ok_648", data.frame(id = 1L))
  expect_equal(dbGetQuery(con, "SELECT id FROM t_tx_ok_648")$id, 1L)
  dbCommit(con)
  expect_equal(
    dbGetQuery(con, "SELECT COUNT(*)::int AS n FROM t_tx_ok_648")$n,
    1L
  )
})

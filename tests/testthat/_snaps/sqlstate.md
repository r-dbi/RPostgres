# printed errors: objects the statement refers to

    Code
      dbGetQuery(con, "SELECT * FROM no_such_table_579")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to prepare query : relation "no_such_table_579" does not exist
      i SQLSTATE: 42P01
      i Position: 15
        LINE 1: SELECT * FROM no_such_table_579
                              ^

---

    Code
      dbGetQuery(con, "SELECT no_such_column FROM pg_class")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to prepare query : column "no_such_column" does not exist
      i SQLSTATE: 42703
      i Position: 8
        LINE 1: SELECT no_such_column FROM pg_class
                       ^

---

    Code
      dbGetQuery(con, "SELECT FROM WHERE")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to prepare query : syntax error at or near "WHERE"
      i SQLSTATE: 42601
      i Position: 13
        LINE 1: SELECT FROM WHERE
                            ^

---

    Code
      dbGetQuery(con, "SELECT 1,\r\n  '{x}', no_such_column\nFROM pg_class")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to prepare query : column "no_such_column" does not exist
      i SQLSTATE: 42703
      i Position: 21
        LINE 2:   '{x}', no_such_column
                         ^

---

    Code
      dbGetQuery(con, paste("SELECT", strrep("1, ", 30), "no_such_column,", strrep(
        "2, ", 30), "3"))
    Condition
      Error in `dbSendQuery()`:
      ! Failed to prepare query : column "no_such_column" does not exist
      i SQLSTATE: 42703
      i Position: 99
        LINE 1: ... 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,  no_such_co...
                                                                     ^

# printed errors: statements run by the server

    Code
      dbExecute(con, "DO $$ BEGIN EXECUTE 'SELECT * FROM no_such_table_579'; END $$")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to fetch row : relation "no_such_table_579" does not exist
      i SQLSTATE: 42P01
      i Internal query: SELECT * FROM no_such_table_579
      i Internal position: 15
        LINE 1: SELECT * FROM no_such_table_579
                              ^
      i Context: PL/pgSQL function inline_code_block line 1 at EXECUTE

---

    Code
      dbExecute(con,
        "DO $$ BEGIN EXECUTE 'SELECT *\n  FROM no_such_table_579'; END $$")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to fetch row : relation "no_such_table_579" does not exist
      i SQLSTATE: 42P01
      i Internal query: SELECT *
          FROM no_such_table_579
      i Internal position: 17
        LINE 2:   FROM no_such_table_579
                       ^
      i Context: PL/pgSQL function inline_code_block line 1 at EXECUTE

# printed errors: constraint violations

    Code
      dbExecute(con, "INSERT INTO t579_print VALUES (1, 1)")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to fetch row : duplicate key value violates unique constraint "t579_print_pkey"
      i SQLSTATE: 23505
      i Detail: Key (id)=(1) already exists.
      i Schema: pg_temp_N
      i Table: t579_print
      i Constraint: t579_print_pkey

---

    Code
      dbExecute(con, "INSERT INTO t579_print VALUES (2, NULL)")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to fetch row : null value in column "x" violates not-null constraint
      i SQLSTATE: 23502
      i Detail: Failing row contains (2, null).
      i Schema: pg_temp_N
      i Table: t579_print
      i Column: x

---

    Code
      dbExecute(con, "INSERT INTO t579_print VALUES (3, -1)")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to fetch row : new row for relation "t579_print" violates check constraint "t579_print_x_check"
      i SQLSTATE: 23514
      i Detail: Failing row contains (3, -1).
      i Schema: pg_temp_N
      i Table: t579_print
      i Constraint: t579_print_x_check

---

    Code
      dbAppendTable(con, "t579_print", data.frame(id = 1L, x = 1L))
    Condition
      Error in `dbAppendTable()`:
      ! COPY returned error : duplicate key value violates unique constraint "t579_print_pkey"
      i SQLSTATE: 23505
      i Detail: Key (id)=(1) already exists.
      i Context: COPY t579_print, line 1
      i Schema: pg_temp_N
      i Table: t579_print
      i Constraint: t579_print_pkey

# printed errors: data type

    Code
      dbGetQuery(con, "SELECT 'abc'::int")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to prepare query : invalid input syntax for type integer: "abc"
      i SQLSTATE: 22P02
      i Position: 8
        LINE 1: SELECT 'abc'::int
                       ^

---

    Code
      dbGetQuery(con, "SELECT (-1)::pg_temp.posint_579")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to fetch row : value for domain posint_579 violates check constraint "posint_579_check"
      i SQLSTATE: 23514
      i Schema: pg_temp_N
      i Data type: posint_579
      i Constraint: posint_579_check

# printed errors: raised by PL/pgSQL

    Code
      dbExecute(con,
        "DO $$ BEGIN RAISE EXCEPTION 'boom' USING ERRCODE = 'FS002', DETAIL = 'more', HINT = 'fix it'; END $$;")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to fetch row : boom
      i SQLSTATE: FS002
      i Detail: more
      i Hint: fix it
      i Context: PL/pgSQL function inline_code_block line 1 at RAISE

---

    Code
      dbGetQuery(con, "SELECT pg_temp.f579()")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to fetch row : division by zero
      i SQLSTATE: 22012
      i Context: SQL expression "1 / 0"
        PL/pgSQL function pg_temp_N.f579() line 1 at RETURN

---

    Code
      dbFetch(res)
    Condition
      Error in `dbFetch()`:
      ! Failed to fetch row : division by zero
      i SQLSTATE: 22012


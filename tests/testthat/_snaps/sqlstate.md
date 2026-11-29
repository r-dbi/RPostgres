# server errors are formatted nicely

    Code
      dbGetQuery(con, "SELECT * FROM no_such_table_579")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to prepare query : ERROR:  relation "no_such_table_579" does not exist

---

    Code
      dbExecute(con,
        "DO $$ BEGIN RAISE EXCEPTION 'boom' USING ERRCODE = 'FS002'; END $$;")
    Condition
      Error in `dbSendQuery()`:
      ! Failed to fetch row : ERROR:  boom

---

    Code
      dbAppendTable(con, "t579_snap", data.frame(id = 1L))
    Condition
      Error in `dbAppendTable()`:
      ! COPY returned error : ERROR:  duplicate key value violates unique constraint "t579_snap_pkey"

---

    Code
      dbFetch(res)
    Condition
      Error in `dbFetch()`:
      ! Failed to fetch row : ERROR:  division by zero


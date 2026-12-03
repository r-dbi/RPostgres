# connect_default() reports every failed attempt, first lines only

    Code
      connect_default()
    Condition
      Error:
      ! * libpq defaults: Connection refused
      * host /a: Connection refused
      * host localhost: Connection refused


# Transaction isolation levels

This directory contains examples that demonstrate how PostgreSQL behaves at
different transaction isolation levels.

## Transaction isolation levels

- [`READ COMMITTED`](./read-committed/README.md):
  Each command sees only committed data, but repeated reads within one
  transaction may observe different values.
- [`REPEATABLE READ`](./repeatable-read/README.md):
  All queries in one transaction use the same snapshot of committed data.
- [`SERIALIZABLE`](./serializable/README.md):
  Transactions are protected from serialization anomalies. PostgreSQL may
  abort one of the conflicting transactions, requiring the application to
  retry it.

## Start the interactive sessions

The `READ COMMITTED` directory contains a launcher. Run it in two separate
VS Code terminals:

```bash
./examples/transactions/read-committed/start-session.sh
```

The launcher performs the following setup before opening an interactive
`psql` session:

1. Creates the `demo_trans_isolation` database if it does not exist.
2. Creates the shared `demo` role if it does not exist.
3. Runs every SQL file in the `sql` directory in filename order.
4. Opens `psql` using the `demo` role and the `READ COMMITTED` isolation level.

After starting both sessions, paste one transaction's SQL into the first
session and the other transaction's SQL into the second session.

The launcher connects to `pgsql` as `postgres` by default. Set `PGHOST`,
`PGPORT`, or `PGADMINUSER` to use different connection settings. Set
`PGDATABASE` to use a database name other than `demo_trans_isolation`.

> [!NOTE]
> Each invocation of the launcher resets the sample table. Start both sessions
> before beginning the transaction scenario.

## Check the current transaction isolation level

Run the following command in an interactive `psql` session:

```sql
SHOW TRANSACTION ISOLATION LEVEL;
```

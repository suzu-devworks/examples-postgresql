# PostgreSQL Tips

## Table of Contents <!-- omit in toc -->

- [Environments](#environments)
- [Commands with `psql`](#commands-with-psql)
  - [Connecting to PostgreSQL](#connecting-to-postgresql)
  - [`\help`, `\h`, `\?` Help](#help-h--help)
  - [`\encoding` Encoding Information](#encoding-encoding-information)
  - [`\conninfo` Connection Information](#conninfo-connection-information)
- [Database Information and Meta Commands](#database-information-and-meta-commands)
  - [`\list`, `\l` Databases Information](#list-l-databases-information)
  - [`\connect`, `\c` Connect to Database](#connect-c-connect-to-database)
  - [Database version](#database-version)
  - [Current Database](#current-database)
  - [Database Creation and Deletion](#database-creation-and-deletion)
- [Table Information and Meta Commands](#table-information-and-meta-commands)
  - [`\dt` List Tables](#dt-list-tables)
  - [`\d <table_name>` Table Details](#d-table_name-table-details)
  - [Create Tables](#create-tables)
- [Variables](#variables)
- [Tips](#tips)
  - [Character Types](#character-types)
  - [`RESTART IDENTITY`](#restart-identity)
  - [Transaction Identifier](#transaction-identifier)
  - [Use uuid](#use-uuid)

## Environments

- 2026-11-02: PostgreSQL 18.6 (Docker: `postgres:18-alpine`)

## Commands with `psql`

### Connecting to PostgreSQL

```text
# psql -h hostname -p port -U role -d database
```

```bash
psql -U postgres
```

```console
psql (18.6)
Type "help" for help.
```

### `\help`, `\h`, `\?` Help

Display help:

```sql
postgres=# \?
-- \? [commands]          Display help for backslash commands
-- \? options             Display help for psql command-line options
-- \? variables           Display help for special variables
-- \h [NAME]              Display SQL syntax help (use * for all commands)
```

### `\encoding` Encoding Information

Check and configure the encoding:

```sql
postgres=# \encoding
UTF8

-- Configure the encoding
postgres=# SET encoding TO 'UTF8';
```

### `\conninfo` Connection Information

```sql
postgres=# \conninfo
           Connection Information
      Parameter       |        Value        
----------------------+---------------------
 Database             | postgres
 Client User          | postgres
 Socket Directory     | /var/run/postgresql
 Server Port          | 5432
 Options              | 
 Protocol Version     | 3.0
 Password Used        | false
 GSSAPI Authenticated | false
 Backend PID          | 78
 SSL Connection       | false
 Superuser            | on
 Hot Standby          | off
(12 rows)
```

## Database Information and Meta Commands

### `\list`, `\l` Databases Information

List databases:

```sql
postgres-# \l
                                                    List of databases
   Name    |  Owner   | Encoding | Locale Provider |  Collate   |   Ctype    | Locale | ICU Rules |   Access privileges   
-----------+----------+----------+-----------------+------------+------------+--------+-----------+-----------------------
 postgres  | postgres | UTF8     | libc            | en_US.utf8 | en_US.utf8 |        |           | 
 template0 | postgres | UTF8     | libc            | en_US.utf8 | en_US.utf8 |        |           | =c/postgres          +
           |          |          |                 |            |            |        |           | postgres=CTc/postgres
 template1 | postgres | UTF8     | libc            | en_US.utf8 | en_US.utf8 |        |           | =c/postgres          +
           |          |          |                 |            |            |        |           | postgres=CTc/postgres
(3 rows)
```

### `\connect`, `\c` Connect to Database

Connect to a database:

```sql
postgres=# \c db
You are now connected to database "db" as user "postgres".

db=# \connect postgres
You are now connected to database "postgres" as user "postgres".
```

### Database version

Check the connected database version:

```sql
postgres=# SELECT version();
                                            version                                            
-----------------------------------------------------------------------------------------------
 PostgreSQL 18.6 on aarch64-unknown-linux-musl, compiled by gcc (Alpine 15.2.0) 15.2.0, 64-bit
(1 row)
```

### Current Database

Check the connected database (which is also shown in the prompt):

```sql
postgres=# SELECT current_database();
 current_database 
------------------
 postgres
(1 row)
```

### Database Creation and Deletion

```sql
-- Create a database
postgres=# CREATE DATABASE db;
CREATE DATABASE

-- Switch databases
postgres=# \c db
You are now connected to database "db" as user "postgres".

-- The currently connected database cannot be dropped
postgres=# DROP DATABASE db;
ERROR:  cannot drop the currently open database

db=# \connect postgres
You are now connected to database "postgres" as user "postgres".

-- Drop the database
postgres=# DROP DATABASE db;
DROP DATABASE
```

## Table Information and Meta Commands

### `\dt` List Tables

List tables:

```sql
postgres=# \dt
Did not find any tables.

postgres=# \dtS
                      List of tables
   Schema   |           Name           | Type  |  Owner   
------------+--------------------------+-------+----------
 pg_catalog | pg_aggregate             | table | postgres
 pg_catalog | pg_am                    | table | postgres
 pg_catalog | pg_amop                  | table | postgres
 pg_catalog | pg_amproc                | table | postgres
 pg_catalog | pg_attrdef               | table | postgres
 -- More --
```

> Use `\dtS` to include system tables.

### `\d <table_name>` Table Details

Inspect table details:

<!-- spell-checker: disable -->
```sql
postgres=# \d pg_database;
               Table "pg_catalog.pg_database"
     Column     |   Type    | Collation | Nullable | Default 
----------------+-----------+-----------+----------+---------
 oid            | oid       |           | not null | 
 datname        | name      |           | not null | 
 datdba         | oid       |           | not null | 
 encoding       | integer   |           | not null | 
 datlocprovider | "char"    |           | not null | 
 datistemplate  | boolean   |           | not null | 
 datallowconn   | boolean   |           | not null | 
 dathasloginevt | boolean   |           | not null | 
 datconnlimit   | integer   |           | not null | 
 datfrozenxid   | xid       |           | not null | 
 datminmxid     | xid       |           | not null | 
 dattablespace  | oid       |           | not null | 
 datcollate     | text      | C         | not null | 
 datctype       | text      | C         | not null | 
 datlocale      | text      | C         |          | 
 daticurules    | text      | C         |          | 
 datcollversion | text      | C         |          | 
 datacl         | aclitem[] |           |          | 
Indexes:
    "pg_database_oid_index" PRIMARY KEY, btree (oid), tablespace "pg_global"
    "pg_database_datname_index" UNIQUE CONSTRAINT, btree (datname), tablespace "pg_global"
Tablespace: "pg_global"
```
<!-- spell-checker: enable -->

### Create Tables

```sql
-- Create tables
postgres=# CREATE TABLE personals (id INT PRIMARY KEY, name CHARACTER VARYING(60));
CREATE TABLE

postgres=# CREATE TABLE items (id INT PRIMARY KEY, name VARCHAR(120));
CREATE TABLE

postgres=# CREATE TABLE item_owners (id INT PRIMARY KEY, item_id INT, personal_id INT, update_at TIMESTAMPTZ);
CREATE TABLE

postgres=# \dt
             List of tables
 Schema |    Name     | Type  |  Owner   
--------+-------------+-------+----------
 public | item_owners | table | postgres
 public | items       | table | postgres
 public | personals   | table | postgres
(3 rows)
```

## Variables

`psql` provides variable substitution similar to common Unix command shells.
For example, you can set a variable with `\set` and use it in SQL statements.

```sql
postgres=# \set myvar 'Hello, World!'
```

Use `\echo` to check the variable.

```sql
postgres=# \echo :myvar
Hello, World!
```

You can also use the variable in a SQL statement.

```sql
postgres=# SELECT :'myvar';
   ?column?    
---------------
 Hello, World!
(1 row)
```

Note that this is `psql` variable substitution, not a bind variable.

```sql
postgres=# SELECT :myvar;
ERROR:  syntax error at or near ";"
LINE 1: SELECT Hello, World!;

postgres=# SELECT ':myvar';
 ?column? 
----------
 :myvar
(1 row)
```

When run without arguments, `\set` displays the names and values of all currently configured `psql` variables.

```sql
postgres=# \set
 ...
myvar='Hello, World!'
```

## Tips

### Character Types

PostgreSQL provides the following data types for storing strings, with notes in the official documentation.

- `CHAR(n)` / `CHARACTER(n)`:
  Stores fixed-length strings. Values shorter than the specified length are padded with spaces.
- `CHARACTER VARYING(n)` / `VARCHAR(n)`:
  Stores variable-length strings with a maximum length of `n`.
- `TEXT`:
  Stores strings without a length limit.

There is no performance difference between these three types. However, blank-padded types require additional storage
space, and storing data in length-limited columns incurs a small amount of extra CPU processing to check the length.

Although `character(n)` may offer performance benefits in other database systems, it has no such advantage in
PostgreSQL. In fact, because it requires additional storage, it is generally the slowest of these three types.

In most situations, use `text` or `character varying` instead.

### `RESTART IDENTITY`

When deleting all data from a table, reset automatic numbering (`IDENTITY` or `SERIAL`) to its initial value.

```sql
-- Create a table
postgres=# CREATE TABLE users (
    id INT GENERATED ALWAYS AS IDENTITY,
    name VARCHAR(50)
);
CREATE TABLE

-- Insert data
postgres=# INSERT INTO users (name) VALUES ('Alice'), ('Bob'), ('Charlie');
INSERT 0 3

-- 3. Check the data (the IDs are 1, 2, and 3)
postgres=# SELECT * FROM users;
 id |  name   
----+---------
  1 | Alice
  2 | Bob
  3 | Charlie
(3 rows)

-- 4. Truncate the data normally
postgres=# TRUNCATE TABLE users;
TRUNCATE TABLE

-- 5. Insert data (the ID becomes 4)
postgres=# INSERT INTO users (name) VALUES ('Dave')
INSERT 0 1

postgres=# SELECT * FROM users;
 id | name 
----+------
  4 | Dave
(1 row)

-- 6. Truncate the data and reset the ID
postgres=# TRUNCATE TABLE users RESTART IDENTITY;
TRUNCATE TABLE

-- 7. Insert data (the ID becomes 1)
postgres=# INSERT INTO users (name) VALUES ('Eve');
INSERT 0 1

postgres=# SELECT * FROM users;
 id | name 
----+------
  1 | Eve
(1 row)
```

### Transaction Identifier

- [Transaction ID and Snapshot Information Functions](https://www.postgresql.org/docs/current/functions-info.html#FUNCTIONS-INFO-SNAPSHOT)

When a table is involved in a transaction, you can retrieve the transaction ID. For example, the
`pg_current_xact_id()` function returns the current transaction ID.

```sql
postgres=# SELECT pg_current_xact_id();
 pg_current_xact_id 
--------------------
                775
(1 row)
```

You can use this value to record the transaction ID associated with an insert or track operations related to a
specific transaction.

```sql
postgres=# CREATE TABLE order_logs (
    id SERIAL PRIMARY KEY,
    order_id INT,
    status VARCHAR(50),
    -- Column for recording the transaction ID
    tx_id bigint DEFAULT pg_current_xact_id()::text::bigint,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE

-- Insert example data
postgres=# INSERT INTO order_logs (order_id, status) VALUES 
  (101, 'Order received'),
  (101, 'Preparing shipment');
INSERT 0 2

postgres=# INSERT INTO order_logs (order_id, status) VALUES 
  (101, 'Shipped');
INSERT 0 1

-- Check the data
postgres=# SELECT * FROM order_logs;
 id | order_id |   status   | tx_id |         created_at         
----+----------+------------+-------+----------------------------
  1 |      101 | Order received     |   780 | 2026-11-03 13:03:06.382832
  2 |      101 | Preparing shipment |   780 | 2026-11-03 13:03:06.382832
  3 |      101 | Shipped            |   781 | 2026-11-03 13:03:45.277192
(3 rows)
```

> [!WARNING]
> Transaction IDs wrap around after a finite range, so IDs can be reused when many transactions are recorded in the
> same table over a long period. Be aware that old and new transactions can therefore have the same ID. If retaining
> these IDs for a long time, account for transaction ID reuse and consider another way to identify transactions.

### Use uuid

PostgreSQL 13.0 and later support UUIDs without an extension.

```sql
postgres=# SELECT gen_random_uuid();
           gen_random_uuid            
--------------------------------------
 230678e7-33a5-4082-a692-c9b66f6f9872
(1 row)
```

PostgreSQL 18 supports database-side generation of timestamp-based, chronologically sortable UUIDv7 values.

```sql
postgres=# select uuidv7() ;
                uuidv7                
--------------------------------------
 01a1a185-b75d-77eb-a8c3-edb2ecd73bcc
(1 row)

postgres=# select uuidv7() ;
                uuidv7                
--------------------------------------
 01a1a185-bf19-7fd9-a22b-1d944779536b
(1 row)
```

> These appear to be ordered.

With the addition of `uuidv7()`, `gen_random_uuid()` can be used as an alias for `uuidv4()`.

```sql
postgres=# select uuidv4() ;
                uuidv4                
--------------------------------------
 380c0e1b-ad1d-4887-8010-276f6532c75e
(1 row)
```

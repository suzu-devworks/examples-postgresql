# PostgreSQL Configuration

## Table of Contents <!-- omit in toc -->

- [Overview](#overview)
- [Environments](#environments)
- [Installation](#installation)
  - [Using Docker](#using-docker)
  - [Environment Variables and Options](#environment-variables-and-options)
  - [Connect to postgres from psql](#connect-to-postgres-from-psql)
- [Troubleshoot](#troubleshoot)
  - [(SOLVED) ERROR column c.relhasoids does not exist](#solved-error-column-crelhasoids-does-not-exist)

## Overview

PostgreSQL is an open-source relational database management system (RDBMS) known for its extensibility and SQL
compliance. It provides a rich set of enterprise-ready features, including ACID-compliant transactions,
automatically updatable views, materialized views, triggers, foreign keys, and stored procedures.

- [PostgreSQL: The world's most advanced open source database](https://www.postgresql.org/)

## Environments

- 2020-10-22: PostgreSQL 13.0 (Docker: `postgres:13-alpine`)
- 2020-09-05: PostgreSQL 12.4 (Docker: `postgres:12-alpine`)
- 2026-11-02: PostgreSQL 18.6 (Docker: `postgres:18-alpine`)

## Installation

### Using Docker

Docker Hub: [postgres - Docker Hub](https://hub.docker.com/_/postgres)

```bash
docker run --name some-postgres \
  -e POSTGRES_PASSWORD=***** \
  -e POSTGRES_INITDB_ARGS="--encoding=UTF-8 --locale=ja_JP.UTF8" \
  -d postgres:18-alpine
```

### Environment Variables and Options

| Option / Variable | Description |
| :--- | :--- |
| `VOLUME /var/lib/postgresql/data` | Volume used to store database data |
| `(VOLUME)/docker-entrypoint-initdb.d/*` | Directory containing initialization scripts (`.sql` and `.sh`) |
| `EXPOSE 5432` | Default PostgreSQL port |
| `POSTGRES_USER` | Default superuser name (`postgres` when omitted) |
| `POSTGRES_PASSWORD` | Required password for the superuser |
| `POSTGRES_INITDB_ARGS` | Additional arguments passed to `initdb`, such as encoding and locale options |

### Connect to postgres from psql

```console
$ docker exec -it some-postgres psql -U postgres

psql (12.4)
Type "help" for help.
```

```sql
postgres=# 

-- Exit the command line
postgres=# \q
```

## Troubleshoot

### (SOLVED) ERROR column c.relhasoids does not exist

```text
docker-# \d users
ERROR:  column c.relhasoids does not exist
LINE 1: ...riggers, c.relrowsecurity, c.relforcerowsecurity, c.relhasoi...
                                                             ^
```

Cause:

This occurs when a `psql` client older than the PostgreSQL 12 server connects to it because the `relhasoids` column
was removed in PostgreSQL 12.

Solution:

Install and update to the latest `postgresql-client` on environments such as Debian 9.

```bash
# Remove the old client and add the repository
sudo apt remove -y postgresql-client
wget --quiet -O - https://www.postgresql.org/media/keys/ACCC4CF8.asc | sudo apt-key add -
sudo echo "deb http://apt.postgresql.org/pub/repos/apt/ `lsb_release -cs`-pgdg main" | sudo tee /etc/apt/sources.list.d/pgdg.list

# Install the latest version
sudo apt update
sudo apt install -y postgresql-client-12
```

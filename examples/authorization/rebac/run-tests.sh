#!/usr/bin/env bash

set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
database="${PGDATABASE:-demo_authz_rebac}"
host="${PGHOST:-pgsql}"
user="${PGUSER:-postgres}"

dropdb --if-exists --host="$host" --username="$user" "$database"
createdb --host="$host" --username="$user" "$database"

connection=(--no-psqlrc --host="$host" --username="$user" --dbname="$database")

for sql_file in \
  01_role.sql \
  02_tenant-isolation-schema.sql \
  03_rebac-schema.sql \
  04_seed.sql; do
  psql "${connection[@]}" --set=ON_ERROR_STOP=1 \
    --file="$script_dir/sql/$sql_file"
done

# This test suite intentionally includes SQL errors and reports their outcomes.
psql "${connection[@]}" --file="$script_dir/sql/05_tests.sql"

#!/usr/bin/env bash

set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
isolation_level="$(basename -- "$script_dir")"
database="${PGDATABASE:-demo_trans_isolation}"
host="${PGHOST:-pgsql}"
port="${PGPORT:-5432}"
admin_user="${PGADMINUSER:-${PGUSER:-postgres}}"
role="demo"
transaction_isolation="${isolation_level//-/ }"

sql_dir="$script_dir/sql"
mapfile -d '' sql_files < <(find "$sql_dir" -maxdepth 1 -type f -name '*.sql' -print0 | sort -z)

if [[ "${#sql_files[@]}" -eq 0 ]]; then
  echo "No SQL files found: $sql_dir" >&2
  exit 1
fi

admin_connection=(
  --no-psqlrc
  --host="$host"
  --port="$port"
  --username="$admin_user"
)

database_exists="$(
  psql "${admin_connection[@]}" \
    --dbname=postgres \
    --quiet \
    --tuples-only \
    --no-align \
    --command="SELECT 1 FROM pg_database WHERE datname = '$database'"
)"

if [[ "$database_exists" != "1" ]]; then
  createdb \
    --host="$host" \
    --port="$port" \
    --username="$admin_user" \
    --owner="$admin_user" \
    "$database"
fi

psql "${admin_connection[@]}" \
  --dbname=postgres \
  --quiet \
  --set=ON_ERROR_STOP=1 \
  --command="DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$role') THEN
    CREATE ROLE $role LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
  END IF;
END
\$\$;"

for sql_file in "${sql_files[@]}"; do
  psql "${admin_connection[@]}" \
    --dbname="$database" \
    --quiet \
    --set=ON_ERROR_STOP=1 \
    --file="$sql_file"
done

escaped_isolation="${transaction_isolation// /\\ }"
export PGOPTIONS="${PGOPTIONS:+${PGOPTIONS} }-c role=$role -c default_transaction_isolation=$escaped_isolation"

exec psql "${admin_connection[@]}" \
  --dbname="$database" \
  --set="PROMPT1=$role@$database ($isolation_level)> " \
  --set="PROMPT2=$role@$database ($isolation_level)> "

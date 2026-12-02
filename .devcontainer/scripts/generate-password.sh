#!/bin/sh
script_dir=$(realpath "$(dirname "$0")")
password_file="${script_dir}/../.db_password"

if [ -f "${password_file}" ] && [ "$1" != "--force" ]; then
    echo "Password file already exists: ${password_file}"
    exit 1
fi

rm -f "${password_file}"
# spell-checker: words urandom
cat /dev/urandom | LC_CTYPE=C tr -dc 'a-zA-Z0-9!@#\$%&/:;\^()_+\-=<>?' | fold -w 24 | head -n 1 > "${password_file}"
chmod 400 "${password_file}"

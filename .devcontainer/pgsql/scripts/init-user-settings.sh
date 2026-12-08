#!/bin/sh

PASS=$(sed -e 's/\\/\\\\/g' -e 's/:/\\:/g' /run/secrets/db_password)
echo "pgsql:5432:*:postgres:${PASS}" >> ~/.pgpass
chmod 600 ~/.pgpass

#!/usr/bin/env bash

set -euo pipefail

repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repository_root"

test_scripts=(
  examples/auditing/audit-log/run-tests.sh
  examples/authorization/tenant-isolation/run-tests.sh
  examples/authorization/tenant-rbac/run-tests.sh
  examples/authorization/tenant-shared/run-tests.sh
  examples/authorization/rebac/run-tests.sh
)

for test_script in "${test_scripts[@]}"; do
  echo "==> Running $test_script"
  "$test_script"
done

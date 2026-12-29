#!/usr/bin/env bash
# Keep the build/test core connection-based and container agnostic.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

for file in \
  build/build.sh \
  tests/run-tests.sh \
  tests/provision-test-env.sh \
  tests/run-tests-against-db.sh \
  tests/cleanup-test-env.sh
do
  if grep -Eiq '^[[:space:]]*podman[[:space:]]|lib/oracle_container[.]sh' "$REPO_ROOT/$file"; then
    fail "$file must remain connection-string based and container agnostic"
  fi
done

grep -q 'SQL_CONNECTION' "$REPO_ROOT/build/build.sh" || fail "build core must expose its database connection"
grep -q -- '--admin-connect' "$REPO_ROOT/tests/run-tests.sh" || fail "test core must expose its admin connection"
grep -q -- '--build-only' "$REPO_ROOT/tests/provision-test-env.sh" || fail "provisioning must expose its performance-only mode"
grep -q -- '--build-only' "$REPO_ROOT/tests/run-performance-tests.sh" || fail "performance runner must request minimal provisioning"
echo "container-agnostic core contract test passed"

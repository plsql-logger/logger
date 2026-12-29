#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/lib/admin_env.sh"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

[[ $(derive_locator 'TEST/"@secret"@test') == test ]] || fail "part of the password taken for the locator"

test_root="$(mktemp -d)"
trap 'rm -rf "$test_root"' EXIT
manifest="$test_root/test-env.manifest"

for prefix in X A_B RCCA; do
  for tag in A B PCUR BUILD; do
    generated=$(compose_test_password "$prefix" "$tag")
    (( ${#generated} >= 12 )) || fail "password too short for ADB with $prefix/$tag"
  done
done

context_owner_a="$(compose_context_owner_name 'LOGGER_TEST' 'A')"
context_owner_b="$(compose_context_owner_name 'LOGGER_TEST' 'B')"
[[ "$context_owner_a" != "$context_owner_b" ]] || fail "context test owners are not distinct"
[[ "${context_owner_a:0:23}" == "${context_owner_b:0:23}" ]] || fail "context test owners do not share the legacy prefix"
[[ ${#context_owner_a} -le 30 && ${#context_owner_b} -le 30 ]] || fail "context test owner exceeds harness identifier buffers"

for variable in \
  PREFIX ADMIN_CONNECT EFFECTIVE_ADMIN_CONNECT ADMIN_USER ADMIN_PWD LOCATOR \
  APEX_PRESENT TABLESPACE_MODE DATA_TABLESPACE TEMP_TABLESPACE \
  BUILD_USER BUILD_PWD A_USER A_PWD B_USER B_PWD \
  A_DEMO_USER A_DEMO_PWD A_DEMO_OLD_USER A_DEMO_OLD_PWD \
  B_DEMO_USER B_DEMO_PWD
do
  printf -v "$variable" '%s' "value for $variable"
done

touch "$manifest"
chmod 644 "$manifest"
write_test_env_manifest "$manifest"

[[ "$(stat -c '%a' "$manifest")" == 600 ]] || fail "credential manifest is not mode 0600"
grep -Fq 'EFFECTIVE_ADMIN_CONNECT=value\ for\ EFFECTIVE_ADMIN_CONNECT' "$manifest" || fail "manifest content was not written"
grep -q "^B_DEMO_USER=" "$manifest" || fail "missing fresh owner consumer"
if grep -q "^NC_" "$manifest"; then fail "redundant owner persisted"; fi
if grep -q '^ADMIN_CONNECT=' "$manifest"; then
  fail "manifest persisted the bootstrap administrator connection"
fi

printf 'admin environment contract test passed\n'

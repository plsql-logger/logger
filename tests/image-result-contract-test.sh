#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/lib/image_result.sh"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
expect_failure() {
  local pattern="$1" file="$2" output
  if output="$(read_free_image_result "$file" 2>&1)"; then fail "invalid result unexpectedly passed: $file"; fi
  grep -Fq "$pattern" <<<"$output" || fail "failure did not contain '$pattern': $output"
}

test_root="$(mktemp -d)"
trap 'rm -rf "$test_root"' EXIT
cat > "$test_root/result.json" <<'EOF'
{
  "schema_version": 1,
  "provider": {"id": "free"},
  "features": ["apex"],
  "images": {"database": {"image": "localhost/plsql-logger-test-db:v1", "image_id": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}},
  "runtime": {"database": {
    "required_secrets": ["oracle_pwd"],
    "volumes": {"data": "/opt/oracle/oradata"},
    "endpoints": {"sql": {"container_port": 1521, "protocol": "tcp"}}
  }}
}
EOF

mapfile -t values < <(read_free_image_result "$test_root/result.json")
[[ "${values[0]}" == localhost/plsql-logger-test-db:v1 ]] || fail "image reference was not returned"
[[ "${values[1]}" == "$(printf 'a%.0s' {1..64})" ]] || fail "image ID was not returned"
sed 's/"id": "free"/"id": "adb-free"/' "$test_root/result.json" > "$test_root/adb.json"
expect_failure "provider must be free" "$test_root/adb.json"
grep -v '"features"' "$test_root/result.json" > "$test_root/no-features.json"
expect_failure "APEX feature is missing" "$test_root/no-features.json"
sed 's/"features": \["apex"\]/"features": ["ords"]/' "$test_root/result.json" > "$test_root/no-apex.json"
expect_failure "APEX feature is missing" "$test_root/no-apex.json"
sed 's#/opt/oracle/oradata#/u01/data#' "$test_root/result.json" > "$test_root/volume.json"
expect_failure "data volume target is invalid" "$test_root/volume.json"
sed 's/"container_port": 1521/"container_port": 1522/' "$test_root/result.json" > "$test_root/port.json"
expect_failure "SQL endpoint is invalid" "$test_root/port.json"
sed 's/"oracle_pwd"/"ADMIN_PASSWORD"/' "$test_root/result.json" > "$test_root/secret.json"
expect_failure "oracle_pwd runtime secret is missing" "$test_root/secret.json"
if output="$("$SCRIPT_DIR/run-tests-with-image.sh" --result "$test_root/adb.json" 2>&1)"; then
  fail "image runner accepted an ADB result"
fi
grep -Fq "Invalid image-factory result" <<<"$output" || fail "runner did not propagate contract validation failure"
# Simulate a concurrent creator winning after the initial name checks.
export TRACE="$test_root/trace"
cat > "$test_root/podman" <<'MOCK'
#!/usr/bin/env bash
echo "$*" >>"$TRACE"
case "$1 $2" in
  'image inspect') printf 'a%.0s' {1..64} ;;
  'container exists'|'volume exists'|'secret inspect') exit 1 ;;
  'volume create') echo "${4#*=}" >"$TRACE.volume" ;;
  'volume inspect') cat "$TRACE.volume" ;;
  'volume rm'|'secret rm') ;;
  'secret create')
    if [[ $FAIL_STAGE == secret ]]; then echo unrelated; exit 1; fi
    echo own-secret ;;
  'run -d') echo unrelated; exit 1 ;;
  *) exit 2 ;;
esac
MOCK
# The runner checks for a SQL client before creating the first resource.
cat > "$test_root/sqlplus" <<'MOCK'
#!/usr/bin/env bash
[[ $1 == -v ]] || exit 1
echo 'SQL*Plus: mock'
MOCK
chmod +x "$test_root/podman" "$test_root/sqlplus"
export SQL_CLI="$test_root/sqlplus"
for stage in secret container; do
  : >"$TRACE"
  if PATH="$test_root:$PATH" FAIL_STAGE="$stage" "$SCRIPT_DIR/run-tests-with-image.sh" --result "$test_root/result.json"; then
    fail "unexpected success at $stage"
  fi
  grep -q '^volume rm ' "$TRACE" || fail 'owned volume leaked'
  if grep -Eq '^rm |^secret rm ' "$TRACE" && [[ $stage == secret ]]; then fail 'removed unrelated resource'; fi
  if grep -E '^rm |^secret rm ' "$TRACE" | grep -vx 'secret rm own-secret'; then fail 'removed unrelated resource'; fi
  if [[ $stage == container ]]; then grep -qx 'secret rm own-secret' "$TRACE" || fail 'owned secret leaked'; fi
done
printf 'image result contract test passed\n'

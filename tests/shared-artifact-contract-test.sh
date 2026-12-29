#!/usr/bin/env bash
# Copyright (C) 2026 Roland Detterbeck
# Verify that parallel provider runners build their shared artifact only once.
set -Eeuo pipefail
trap 'echo "FAIL $0:$LINENO: $BASH_COMMAND" >&2' ERR

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(<"$REPO_ROOT/VERSION")"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/tests/lib" "$TEST_ROOT/build" "$TEST_ROOT/output"
mkdir "$TEST_ROOT/source" "$TEST_ROOT/docs"
touch "$TEST_ROOT"/{README.md,LICENSE,CHANGELOG.md,CONTRIBUTING.md,tests/README.md}
cp "$REPO_ROOT/tests/run-tests-against-db.sh" "$TEST_ROOT/tests/"
cp "$REPO_ROOT/tests/lib/harness.sh" "$TEST_ROOT/tests/lib/"

cat >"$TEST_ROOT/tests/lib/admin_env.sh" <<'EOF'
build_user_connect() { printf 'fake'; }
EOF

cat >"$TEST_ROOT/tests/lib/sqlplus.sh" <<'EOF'
oracle_sql_cmd() { printf 'true'; }
EOF

cat >"$TEST_ROOT/build/build.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
output_dir=""
output_zip=""
while [ $# -gt 0 ]; do
  case "$1" in
    --output-dir) output_dir="$2"; shift 2 ;;
    --output-zip) output_zip="$2"; shift 2 ;;
    *) shift ;;
  esac
done
printf 'build\n' >>"$ARTIFACT_BUILD_TRACE"
sleep 1
mkdir -p "$output_dir" "$(dirname "$output_zip")"
echo installer >"$output_dir/logger_install.sql"
[[ ${FAIL_BUILD:-0} == 0 ]] || exit 7
echo noop >"$output_dir/logger_no_op.sql"
echo uninstall >"$output_dir/uninstall_logger.sql"
(cd "$output_dir" && zip -q "$output_zip" ./*.sql)
EOF
chmod +x "$TEST_ROOT/build/build.sh" "$TEST_ROOT/tests/run-tests-against-db.sh"

manifest_values='BUILD_USER=X
BUILD_PWD=X
LOCATOR=X
EFFECTIVE_ADMIN_CONNECT=fake
A_USER=X
A_PWD=X
B_USER=X
B_PWD=X
A_DEMO_USER=X
A_DEMO_PWD=X
A_DEMO_OLD_USER=X
A_DEMO_OLD_PWD=X
B_DEMO_USER=X
B_DEMO_PWD=X'
printf 'PREFIX=PROVIDER_ONE\n%s\n' "$manifest_values" >"$TEST_ROOT/one.manifest"
printf 'PREFIX=PROVIDER_TWO\n%s\n' "$manifest_values" >"$TEST_ROOT/two.manifest"

export ARTIFACT_BUILD_TRACE="$TEST_ROOT/build.trace"
export LOGGER_TEST_TIMING_LOG="$TEST_ROOT/timings.log"
artifact_dir="$TEST_ROOT/output/current-artifact"

"$TEST_ROOT/tests/run-tests-against-db.sh" --manifest "$TEST_ROOT/one.manifest" \
  --version "$VERSION" --artifact-only --keep-artifact --artifact-dir "$artifact_dir" &
one_pid=$!
"$TEST_ROOT/tests/run-tests-against-db.sh" --manifest "$TEST_ROOT/two.manifest" \
  --version "$VERSION" --artifact-only --keep-artifact --artifact-dir "$artifact_dir" &
two_pid=$!

wait "$one_pid"
wait "$two_pid"
[ "$(wc -l <"$ARTIFACT_BUILD_TRACE")" -eq 1 ]
[ -f "$artifact_dir/$VERSION/logger_install.sql" ]
grep -q 'artifact build finished' "$LOGGER_TEST_TIMING_LOG"
grep -q 'artifact wait finished' "$LOGGER_TEST_TIMING_LOG"
runner=("$TEST_ROOT/tests/run-tests-against-db.sh" --manifest "$TEST_ROOT/one.manifest"
        --version "$VERSION" --artifact-only --artifact-dir "$artifact_dir")
"${runner[@]}" --keep-artifact
[[ $(wc -l <"$ARTIFACT_BUILD_TRACE") == 1 ]]
mkdir "$artifact_dir.build-lock"
# The next runs fail on purpose. Their messages would only confuse.
if LOGGER_ARTIFACT_WAIT_SECONDS=0 "${runner[@]}" --keep-artifact >"$TEST_ROOT/expected.log" 2>&1; then false; fi
rmdir "$artifact_dir.build-lock"

# Leave the previous product in place while a forced rebuild fails.
FAIL_BUILD=1 "${runner[@]}" >>"$TEST_ROOT/expected.log" 2>&1 &
builder=$!
for _ in {1..100}; do
  [[ -d $artifact_dir.build-lock ]] && break
  sleep .02
done
if "${runner[@]}" --keep-artifact >>"$TEST_ROOT/expected.log" 2>&1; then false; fi
if wait "$builder"; then false; fi
grep -q 'artifact wait failed' "$LOGGER_TEST_TIMING_LOG"
"${runner[@]}" --keep-artifact
[[ $(wc -l <"$ARTIFACT_BUILD_TRACE") == 3 ]]
echo changed >"$TEST_ROOT/source/input.sql"
"${runner[@]}" --keep-artifact
[[ $(wc -l <"$ARTIFACT_BUILD_TRACE") == 4 ]]
echo damaged >"$artifact_dir/$VERSION/logger_install.sql"
if "${runner[@]}" --reuse-only >>"$TEST_ROOT/expected.log" 2>&1; then false; fi
[[ $(wc -l <"$ARTIFACT_BUILD_TRACE") == 4 ]]
"${runner[@]}" --keep-artifact
[[ $(wc -l <"$ARTIFACT_BUILD_TRACE") == 5 ]]
grep -Fxq installer "$artifact_dir/$VERSION/logger_install.sql"
expected=5
for guide in CHANGELOG.md CONTRIBUTING.md tests/README.md; do
  echo changed >"$TEST_ROOT/$guide"
  "${runner[@]}" --keep-artifact
  (( ++expected ))
  [[ $(wc -l <"$ARTIFACT_BUILD_TRACE") == "$expected" ]]
done
printf 'shared artifact contract test passed\n'

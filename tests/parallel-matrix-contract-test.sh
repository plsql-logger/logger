#!/usr/bin/env bash
# Copyright (C) 2026 Roland Detterbeck
# Verify full-matrix orchestration without requiring Oracle or Podman.
set -Eeuo pipefail
trap 'echo "FAIL $0:$LINENO: $BASH_COMMAND" >&2' ERR

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT
mkdir "$TEST_ROOT/bin"
printf '#!/bin/sh\nexit 1\n' >"$TEST_ROOT/bin/podman"
chmod +x "$TEST_ROOT/bin/podman"
for selector in --adb --apex-only; do
  for first in "$selector" --no-apex; do
    second=--no-apex
    if [[ $first == --no-apex ]]; then second=$selector; fi
    status=0
    PATH="$TEST_ROOT/bin:$PATH" "$REPO_ROOT/tests/run-tests-fresh.sh" "$first" "$second" >"$TEST_ROOT/options" 2>&1 || status=$?
    [[ $status == 2 ]]
    grep -Fxq 'Cannot combine --no-apex with --adb or --apex-only.' "$TEST_ROOT/options"
  done
done

mkdir -p "$TEST_ROOT/tests/lib" "$TEST_ROOT/output"
cp "$REPO_ROOT/VERSION" "$TEST_ROOT/"
cp "$REPO_ROOT/tests/run-tests.sh" "$TEST_ROOT/tests/run-tests.sh"
cp "$REPO_ROOT/tests/lib/"*.sh "$TEST_ROOT/tests/lib/"

cat >"$TEST_ROOT/tests/lib/admin_env.sh" <<'EOF'
sanitize_prefix() { printf '%s' "$1"; }
EOF

cat >"$TEST_ROOT/tests/provision-test-env.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
while [ $# -gt 0 ]; do
  case "$1" in
    --output-dir) output_dir="$2"; shift 2 ;;
    *) shift ;;
  esac
done
mkdir -p "$output_dir"
printf 'PREFIX=TEST\n' >"$output_dir/test-env.manifest"
EOF

cat >"$TEST_ROOT/tests/cleanup-test-env.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat >"$TEST_ROOT/tests/run-tests-against-db.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "${LOGGER_TEST_RUN_TIMESTAMP:-}" = "2026-09-04_15-13-05" ] || exit 4
prepared=""
scenario=""
results_file=""
artifact_only=0
while [ $# -gt 0 ]; do
  case "$1" in
    --prepared-artifact) prepared=$2; shift 2 ;;
    --scenario) scenario="$2"; shift 2 ;;
    --results-file) results_file="$2"; shift 2 ;;
    --artifact-only) artifact_only=1; shift ;;
    *) shift ;;
  esac
done
if [ "$artifact_only" -eq 1 ]; then
  printf 'artifact\n' >>"$MATRIX_TRACE"
  touch "$MATRIX_ARTIFACT"
  exit 0
fi
if [[ -n $prepared ]]; then
  test -s "$prepared/extracted/logger_install.sql"
  echo "$prepared" >>"$MATRIX_TRACE"
else
  [ -f "$MATRIX_ARTIFACT" ] || exit 3
fi
if [[ $scenario == B ]]; then
  case ${BAD_B:-} in
    missing) exit 0 ;;
    malformed) echo PASS_COUNT=0 >"$results_file"; exit 0 ;;
    empty) printf 'PASS_COUNT=0\nFAIL_COUNT=0\n' >"$results_file"; exit 0 ;;
    late) printf 'PASS_COUNT=1\nFAIL_COUNT=0\n' >"$results_file"; exit 7 ;;
  esac
fi
if [[ ${FAIL_B:-0} == 1 && $scenario == B ]]; then exit 7; fi
printf 'start-%s\n' "$scenario" | tee -a "$MATRIX_TRACE"
[[ -n $prepared ]] || sleep 1
printf 'PASS_COUNT=1\nFAIL_COUNT=0\n' >"$results_file"
printf 'end-%s\n' "$scenario" >>"$MATRIX_TRACE"
EOF
chmod +x "$TEST_ROOT/tests/"*.sh

export MATRIX_TRACE="$TEST_ROOT/trace"
export MATRIX_ARTIFACT="$TEST_ROOT/artifact"
export LOGGER_TEST_RUN_TIMESTAMP="2026-09-04_15-13-05"
"$TEST_ROOT/tests/run-tests.sh" --admin-connect fake \
  --prefix TEST --output-dir "$TEST_ROOT/output" --run-label no_apex --full-matrix >/dev/null

mapfile -t trace <"$MATRIX_TRACE"
[ "${trace[0]:-}" = artifact ] || { printf 'artifact was not built first\n' >&2; exit 1; }
first_two_lanes=$(printf '%s\n%s\n' "${trace[1]:-}" "${trace[2]:-}" | sort)
[ "$first_two_lanes" = $'start-A\nstart-B' ] || {
  printf 'A and B lanes did not overlap\n' >&2
  exit 1
}
test -f "$TEST_ROOT/tests/logs/2026-09-04_15-13-05_no_apex.log"
grep -Fq '[NO_APEX/A] start-A' "$TEST_ROOT/output/lane_a.log"
grep -Fq '[NO_APEX/B] start-B' "$TEST_ROOT/output/lane_b.log"
grep -Fqx 'PASS_COUNT=2' "$TEST_ROOT/output/suite_results.txt"
grep -Fqx 'FAIL_COUNT=0' "$TEST_ROOT/output/suite_results.txt"

# Reuse the output directory. B exits before writing any new counts.
if FAIL_B=1 "$TEST_ROOT/tests/run-tests.sh" --admin-connect fake \
  --prefix TEST --output-dir "$TEST_ROOT/output" --run-label no_apex --full-matrix >/dev/null; then
  exit 1
fi
[[ ! -e $TEST_ROOT/output/suite_results_b.txt ]]
grep -Fqx 'PASS_COUNT=1' "$TEST_ROOT/output/suite_results.txt"
grep -Fqx 'FAIL_COUNT=1' "$TEST_ROOT/output/suite_results.txt"

cd "$TEST_ROOT"
mkdir 'zip inputs'
archive="$PWD/zip inputs/test.zip"
args=(--admin-connect fake --prefix TEST --output-dir "$PWD/output" --full-matrix)
for file in logger_install.sql logger_no_op.sql uninstall_logger.sql create_user.sql; do echo sql >"$file"; done
mkdir scripts
for file in create_logger_synonyms grant_logger_to_user grant_logger_reader grant_logger_apex_reader migrate_logger_logs_utc; do echo sql >"scripts/$file.sql"; done
zip -q "$archive" VERSION ./*.sql scripts/*.sql
checksum() { (cd 'zip inputs'; sha256sum test.zip >test.zip.sha256); }
checksum
args+=(--release-zip "$archive")
: >"$MATRIX_TRACE"
tests/run-tests.sh "${args[@]}" >valid.log
[[ $(sort -u "$MATRIX_TRACE" | grep -c '/prepared') == 1 ]]
if grep -qx artifact "$MATRIX_TRACE"; then exit 1; fi
grep -Fq "$(sha256sum <"$archive" | cut -d' ' -f1)" valid.log
# The release checks use the same ZIP, even if a sibling suite fails.
(
  mkdir -p release/tests/lib release/tests/sql/logger
  cp "$REPO_ROOT/tests/run-release-tests.sh" release/tests/
  cp "$REPO_ROOT/tests/lib/"*.sh release/tests/lib/
  cp VERSION release/
  cat >bin/mock-client <<'MOCK'
#!/usr/bin/env bash
if [[ $1 == -v ]]; then echo 'SQL*Plus: mock'; exit; fi
input=$(cat)
if [[ $input == *'/logger_install.sql"'* ]]; then
  installer=$(sed -n 's/^@"\(.*\)"/\1/p' <<<"$input")
  cat "${installer%/*}/VERSION" >>"$TRACE"
elif [[ $input == *'release probe'* ]]; then
  echo probe >>"$TRACE"
  echo "${PROBE_COUNT:-1}"
elif [[ $input == *'regexp_like(user,'* ]]; then
  sed -n 's|^connect /@||p' <<<"$input"
fi
MOCK
  for suite in upgrade-compat install-guards optional-jobs; do
    cat >"release/tests/test-$suite.sh" <<'MOCK'
#!/usr/bin/env bash
set -eu
if [[ $1 == --prepared-artifact ]]; then product=$2/extracted; else product=$1; fi
test -s "$product/logger_install.sql"
echo "$product" >>"$TRACE"
[[ $0 != *"$BAD_SUITE.sh" ]]
MOCK
  done
  chmod +x bin/mock-client release/tests/test-*.sh
  export SQL_CLI="$PWD/bin/mock-client" TRACE="$PWD/release.trace"
  export UPGRADE_CONNECT=/@UPG GUARD_CONNECT=/@GUARD MIN_CONNECT=/@RESTRICTED JOB_CONNECT=/@SCHEDULED
  run=(release/tests/run-release-tests.sh --release-zip "$archive")
  export BAD_SUITE=none
  if "${run[@]}" >release.log 2>&1; then false; fi
  if JOB_CONNECT=$MIN_CONNECT "${run[@]}" --compat >release.log 2>&1; then false; fi
  [[ ! -e $TRACE ]]
  "${run[@]}" --compat >release.log
  [[ $(wc -l <"$TRACE") == 3 && $(sort -u "$TRACE" | wc -l) == 1 ]]
  : >"$TRACE"
  if BAD_SUITE=upgrade-compat "${run[@]}" --compat >release.log; then false; fi
  [[ $(wc -l <"$TRACE") == 3 ]]
  grep -q 'upgrade exit=1' release.log
  grep -q 'optional_jobs exit=0' release.log

  # Each source upgrades directly to one target, even with spaces in ZIP paths.
  export PATCH_CONNECT=/@PATCH PATCH_CONSUMER_CONNECT=/@READER
  cd 'zip inputs'
  for v in 27.1.0 27.1.1 27.1.2 27.1.3; do
    echo "$v" >VERSION
    zip -q "logger_$v.zip" VERSION
    (cd ..; zip -q "zip inputs/logger_$v.zip" ./*.sql scripts/*.sql)
    sha256sum "logger_$v.zip" >"logger_$v.zip.sha256"
  done
  cp VERSION ../release/
  cd ..
  rows=(release/tests/run-release-tests.sh --release-zip 'zip inputs/logger_27.1.3.zip'
        --upgrade-from 'zip inputs/logger_27.1.1.zip' --upgrade-from 'zip inputs/logger_27.1.2.zip')
  : >"$TRACE"
  "${rows[@]}" >rows.log
  [[ $(cat "$TRACE") == $'27.1.1\n27.1.3\nprobe\n27.1.2\n27.1.3\nprobe' ]]
  if PROBE_COUNT=0 "${rows[@]}" >rows.log 2>&1; then false; fi
  : >"$TRACE"
  if "${rows[@]}" --upgrade-from 'zip inputs/logger_27.1.3.zip' >rows.log 2>&1; then false; fi
  # A locally built 27.1.0 with a matching sidecar is not the published archive.
  if "${rows[@]}" --upgrade-from 'zip inputs/logger_27.1.0.zip' >rows.log 2>&1; then false; fi
  echo damaged >>'zip inputs/logger_27.1.2.zip'
  if "${rows[@]}" >rows.log 2>&1; then false; fi
  [[ ! -s $TRACE ]]

)

# A provider can fail cleanup even when both lanes returned green counts.
cp "$REPO_ROOT/tests/run-tests-fresh.sh" tests/
cat >tests/lib/oracle_container.sh <<'MOCK'
oracle_sql_cmd() { echo mock; }
check_connect() { return 0; }
podman() { [[ $1 == cp ]]; }
oracle_container() {
  case $2 in
    metadata) echo 'ORACLE_CONTAINER_NAME=test ORACLE_PORT=1 ORACLE_HOST=test ORACLE_SERVICE=test ADB_CONTAINER_NAME=test ADB_HOST=test ADB_DATABASE_NAME=test ADB_WORKLOAD_TIER=test' ;;
    rm) return "${REMOVE_RC:-0}" ;;
  esac
}
MOCK
fresh=(tests/run-tests-fresh.sh --prefix TEST --output-dir "$PWD/providers" --full-matrix --release-zip "$archive")
PATH="$TEST_ROOT/bin:$PATH" "${fresh[@]}" >provider.log || { tail provider.log; exit 1; }
if REMOVE_RC=7 PATH="$TEST_ROOT/bin:$PATH" "${fresh[@]}" >provider.log 2>&1; then
  echo 'Provider cleanup failure ignored' >&2
  exit 1
fi
grep -Fq 'Oracle Free cleanup failed' provider.log
grep -Fq 'ADB Free cleanup failed' provider.log

. tests/lib/artifact.sh
prepare_release "$archive" "$(<VERSION)" snapshot
check_prepared_release snapshot "$(<VERSION)"
echo changed >>snapshot/extracted/logger_install.sql
if check_prepared_release snapshot "$(<VERSION)" >/dev/null 2>&1; then exit 1; fi
if tests/run-tests.sh --admin-connect fake --prepared-artifact snapshot >/dev/null 2>&1; then exit 1; fi
for bad in missing malformed empty late; do
  if BAD_B=$bad tests/run-tests.sh "${args[@]}" >bad.log 2>&1; then exit 1; fi
  grep -Fxq FAIL_COUNT=1 output/suite_results.txt
done

if BAD_B=late tests/run-tests.sh "${args[@]}" --scenario B >bad.log 2>&1; then exit 1; fi
grep -Fxq FAIL_COUNT=1 output/suite_results.txt

reject() {
  rm -f output/test-env.manifest
  : >"$MATRIX_TRACE"
  if tests/run-tests.sh "${args[@]}" >bad.log 2>&1; then exit 1; fi
  [[ ! -s $MATRIX_TRACE && ! -e output/suite_results.txt && ! -e output/test-env.manifest ]]
}
rm "$archive.sha256"
reject
checksum
echo stale >>"$archive"
reject
echo broken >"$archive"
checksum
reject
rm "$archive"
zip -q "$archive" VERSION
checksum
reject
mv VERSION original-version
echo 99.9.9 >VERSION
zip -q "$archive" VERSION ./*.sql scripts/*.sql
mv original-version VERSION
checksum
reject
rm "$archive"
reject

printf 'parallel matrix contract test passed\n'

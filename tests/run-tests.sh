#!/usr/bin/env bash
#
# tests/run-tests.sh
#
# Thin top-level wrapper for the Logger integration tests.
#
# The database lifecycle is split out on purpose:
# - provision-test-env.sh creates a prefix-scoped temporary environment on an
#   existing Oracle database.
# - run-tests-against-db.sh runs the install/upgrade scenarios against that
#   manifest.
# - cleanup-test-env.sh removes the temporary users and tablespaces again.
#
# This keeps the main test entrypoint usable against an already running Oracle
# database without any Podman/container orchestration in the test path.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

. "$SCRIPT_DIR/lib/admin_env.sh"
. "$SCRIPT_DIR/lib/harness.sh"

ADMIN_CONNECT=""
SCHEMA_CONNECT=""
PREFIX=""
OUTPUT_DIR=""
VERSION="$(<"$SCRIPT_DIR/../VERSION")"
SCENARIO="all"
KEEP_ARTIFACT=0
KEEP_ENV=0
ARTIFACT_DIR=""
RELEASE_ZIP=""
PREPARED=""
SNAPSHOT=""
FULL_MATRIX=0
RUN_LABEL="DB"

usage() {
  cat <<'EOF'
Usage:
  tests/run-tests.sh --connect "<empty-schema-connection>" [--version YY.N.patch]
  tests/run-tests.sh --admin-connect "<admin-connection>" [--version YY.N.patch] [options]

Choose one:
  --connect STRING         Build and test in one disposable empty schema.
  --admin-connect STRING   Admin connection to the target Oracle database.

Options:
  --version VERSION        Logger version used for the current artifact build.
  --prefix PREFIX          Prefix for temporary users and tablespaces.
  --output-dir DIR         Directory for the generated manifest and logs.
  --scenario NAME          Scenario to run: A, B or all. Default: all.
  --release-zip PATH      Use a trusted ZIP and PATH.sha256 instead of building.
  --prepared-artifact DIR Reuse a verified snapshot made by the test harness.
  --keep-artifact          Reuse an existing current artifact in the output dir if present.
  --artifact-dir DIR       Directory for the current artifact (default: output dir).
  --run-label LABEL        Prefix parallel lane output with a provider label.
  --full-matrix            Run upgrade A and restricted fresh install B in parallel.
  --keep-env               Skip cleanup of the temporary test environment.
  --help                   Show this help text.

The wrapper provisions the database environment, runs the tests, and cleans up
again unless --keep-env is set. Defaults to the repository VERSION.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --connect)
      SCHEMA_CONNECT="${2:?Missing schema connection}"
      shift 2
      ;;
    --admin-connect|--sys-connect)
      ADMIN_CONNECT="${2:?Missing value for $1}"
      shift 2
      ;;
    --prefix)
      PREFIX="${2:?Missing value for $1}"
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="${2:?Missing value for $1}"
      shift 2
      ;;
    --version)
      VERSION="${2:?Missing value for $1}"
      shift 2
      ;;
    --scenario)
      SCENARIO="${2:?Missing value for $1}"
      shift 2
      ;;
    --run-label)
      RUN_LABEL="${2:?Missing value for $1}"
      shift 2
      ;;
    --release-zip)
      RELEASE_ZIP="${2:?Missing release ZIP}"
      shift 2 ;;
    --prepared-artifact)
      PREPARED="${2:?Missing snapshot}"
      shift 2 ;;
    --keep-artifact)
      KEEP_ARTIFACT=1
      shift
      ;;
    --artifact-dir)
      ARTIFACT_DIR="${2:?Missing value for $1}"
      shift 2
      ;;
    --full-matrix)
      FULL_MATRIX=1
      shift
      ;;
    --keep-env)
      KEEP_ENV=1
      shift
      ;;
    --help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown option: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

# Options win. The environment keeps credentials out of the process list.
if [[ -z "$ADMIN_CONNECT$SCHEMA_CONNECT" ]]; then
  ADMIN_CONNECT="${LOGGER_ADMIN_CONNECT:-}"
  if [[ -z "$ADMIN_CONNECT" ]]; then SCHEMA_CONNECT="${LOGGER_CONNECT:-}"; fi
fi
if [[ -n $RELEASE_ZIP$PREPARED && ( -n $ARTIFACT_DIR || $KEEP_ARTIFACT == 1 ||
      ( -n $RELEASE_ZIP && -n $PREPARED ) ) ]]; then
  echo 'Choose one release input or a build directory.' >&2
  exit 2
fi
case ${SCENARIO^^} in A|B|ALL|NC|AB) ;; *) echo "Invalid scenario" >&2; exit 2 ;; esac

prepare_input() {
  if [[ -n $RELEASE_ZIP$PREPARED ]]; then
    . "$SCRIPT_DIR/lib/artifact.sh"
    select_release
    common_args+=(--prepared-artifact "$PREPARED")
  fi
}
common_args=(--version "$VERSION")
if [[ -n "$SCHEMA_CONNECT" ]]; then
  if [[ -n "$ADMIN_CONNECT$PREFIX$OUTPUT_DIR$ARTIFACT_DIR" || "$SCENARIO" != all ||
        "$KEEP_ARTIFACT$KEEP_ENV$FULL_MATRIX" != 000 || "$RUN_LABEL" != DB ]]; then
    printf 'Only version and release input options can accompany --connect.\n' >&2
    exit 2
  fi
  trap 'if [[ -n $SNAPSHOT ]]; then rm -rf -- "$SNAPSHOT"; fi' EXIT
  prepare_input
  LOGGER_CONNECT="$SCHEMA_CONNECT" "$SCRIPT_DIR/run-tests-against-db.sh" "${common_args[@]}"
  exit 0
fi

if [[ -z "$ADMIN_CONNECT" ]]; then
  printf -- '--admin-connect or LOGGER_ADMIN_CONNECT is required\n' >&2
  usage >&2
  exit 2
fi

if [[ ! $VERSION =~ ^[0-9]{2}\.[0-9]+\.[0-9]+$ ]]; then
  printf "Invalid --version '%s'. Expected YY.N.patch.\n" "$VERSION" >&2
  exit 2
fi

PREFIX="$(sanitize_prefix "${PREFIX:-LG$(date '+%m%d%H%M%S')}")"
OUTPUT_DIR="${OUTPUT_DIR:-$SCRIPT_DIR/tmp/$PREFIX}"
MANIFEST_FILE="$OUTPUT_DIR/test-env.manifest"
LOGGER_TEST_RUN_TIMESTAMP="${LOGGER_TEST_RUN_TIMESTAMP:-$(date '+%Y-%m-%d_%H-%M-%S')}"
export LOGGER_TEST_RUN_TIMESTAMP
LOG_FILE_DIR="$SCRIPT_DIR/logs"
LOG_FILE="$LOG_FILE_DIR/${LOGGER_TEST_RUN_TIMESTAMP}_${RUN_LABEL,,}.log"

mkdir -p "$OUTPUT_DIR" "$LOG_FILE_DIR"
rm -f -- "$OUTPUT_DIR"/suite_results{,_a,_b}.txt
exec > >(tee "$LOG_FILE") 2>&1
printf 'Logging to %s\n' "$LOG_FILE"
printf 'Using prefix %s\n' "$PREFIX"

PROVISIONED=0
A_LANE_PID=""
B_LANE_PID=""
cleanup() {
  local lane_pid
  for lane_pid in "${A_LANE_PID:-}" "${B_LANE_PID:-}"; do
    if [ -n "$lane_pid" ] && kill -0 "$lane_pid" 2>/dev/null; then
      kill "$lane_pid" 2>/dev/null || true
      wait "$lane_pid" 2>/dev/null || true
    fi
  done

  if [[ -n $SNAPSHOT ]]; then rm -rf -- "$SNAPSHOT"; fi
  if [ "$PROVISIONED" -eq 1 ] && [ "$KEEP_ENV" -eq 0 ]; then
    printf 'Cleaning up temporary test environment...\n'
    if ! LOGGER_ADMIN_CONNECT="$ADMIN_CONNECT" "$SCRIPT_DIR/cleanup-test-env.sh" --prefix "$PREFIX" --output-dir "$OUTPUT_DIR"; then
      printf 'Cleanup failed; environment may still exist.\n' >&2
      exit 1
    fi
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
prepare_input

# The child scripts read the connection from the environment, not the command line.
export LOGGER_ADMIN_CONNECT="$ADMIN_CONNECT"

provision_started=$(date +%s)
timing_event "$RUN_LABEL provision started"
printf 'Provisioning temporary test environment...\n'
LOGGER_ADMIN_CONNECT="$ADMIN_CONNECT" "$SCRIPT_DIR/provision-test-env.sh" \
  --prefix "$PREFIX" \
  --output-dir "$OUTPUT_DIR"
PROVISIONED=1
timing_event "$RUN_LABEL provision finished elapsed=$(( $(date +%s) - provision_started ))s"

if [ ! -f "$MANIFEST_FILE" ]; then
  printf 'Manifest not found after provisioning: %s\n' "$MANIFEST_FILE" >&2
  exit 1
fi

printf 'Running tests against %s...\n' "$MANIFEST_FILE"
common_args+=(--manifest "$MANIFEST_FILE")
if [ "$KEEP_ARTIFACT" -eq 1 ]; then
  common_args+=(--keep-artifact)
fi
if [[ -z $PREPARED ]]; then
  common_args+=(--artifact-dir "${ARTIFACT_DIR:-$OUTPUT_DIR/current-artifact}")
fi

DISPLAY_LABEL="$(printf '%s' "$RUN_LABEL" | tr '[:lower:]' '[:upper:]' | tr -c 'A-Z0-9_-' '_')"
TOTAL_PASS=0 TOTAL_FAIL=0
if [ "$FULL_MATRIX" -eq 1 ] && [ "${SCENARIO^^}" = "ALL" ]; then
  # Build once before either lane starts; both lanes then treat the artifact as
  # immutable input instead of racing on the shared output directory.
  if [[ -z $PREPARED ]]; then
    "$SCRIPT_DIR/run-tests-against-db.sh" "${common_args[@]}" --artifact-only
    common_args+=(--reuse-only)
  fi

  a_results="$OUTPUT_DIR/suite_results_a.txt"
  b_results="$OUTPUT_DIR/suite_results_b.txt"
  "$SCRIPT_DIR/run-tests-against-db.sh" "${common_args[@]}" \
    --full-matrix --scenario A --results-file "$a_results" \
    > >(sed -u "s|^|[$DISPLAY_LABEL/A] |" | tee "$OUTPUT_DIR/lane_a.log") 2>&1 &
  A_LANE_PID=$!
  "$SCRIPT_DIR/run-tests-against-db.sh" "${common_args[@]}" \
    --full-matrix --scenario B --results-file "$b_results" \
    > >(sed -u "s|^|[$DISPLAY_LABEL/B] |" | tee "$OUTPUT_DIR/lane_b.log") 2>&1 &
  B_LANE_PID=$!

  a_rc=0 b_rc=0
  wait "$A_LANE_PID" || a_rc=$?
  A_LANE_PID=""
  wait "$B_LANE_PID" || b_rc=$?
  B_LANE_PID=""
  add_suite_result "$a_results" "$a_rc"
  add_suite_result "$b_results" "$b_rc"
else
  rc=0
  "$SCRIPT_DIR/run-tests-against-db.sh" "${common_args[@]}" --scenario "$SCENARIO" \
    --results-file "$OUTPUT_DIR/suite_results.txt" || rc=$?
  add_suite_result "$OUTPUT_DIR/suite_results.txt" "$rc"
fi
printf 'PASS_COUNT=%d\nFAIL_COUNT=%d\n' "$TOTAL_PASS" "$TOTAL_FAIL" >"$OUTPUT_DIR/suite_results.txt"
(( TOTAL_FAIL == 0 )) || exit 1

printf 'Test run finished.\n'

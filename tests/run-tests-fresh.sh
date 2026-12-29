#!/usr/bin/env bash
#
# tests/run-tests-fresh.sh
#
# Convenience wrapper that starts fresh Oracle databases and then delegates
# to the existing-database wrapper. Both the non-APEX and the APEX-enabled
# databases use Oracle's Free and ADB Free images directly with Podman.
# ADB Free ships APEX pre-installed; no manual apxrtins.sql run is needed.
#
# This keeps the orchestration split clean:
# - tests/run-tests.sh provisions and tests against a single database
# - tests/run-tests-fresh.sh decides which temporary databases to create

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

. "$SCRIPT_DIR/lib/admin_env.sh"
. "$SCRIPT_DIR/lib/harness.sh"
. "$SCRIPT_DIR/lib/oracle_container.sh"

RELEASE_ZIP=""
VERSION="$(<"$SCRIPT_DIR/../VERSION")"
PREFIX=""
OUTPUT_DIR=""
SCENARIO="all"
KEEP_CONTAINER=0
KEEP_ENV=0
REUSE_EXISTING=0
RUN_BASELINE=1
NO_APEX_REQUESTED=0
RUN_APEX=0
FULL_MATRIX=0

# Fixed on purpose. The containers are disposable and listen on 127.0.0.1 only.
ORACLE_PASSWORD="Logger_Test_1"
BASELINE_DEFAULT_PORT=15210

# Oracle ADB Free needs four host ports (SQL, mTLS, HTTPS, Mongo); only SQL
# is actually used here, the others just need to not collide with anything
# else this repo's test scripts bind by default.
# Plain alphanumeric, and deliberately not containing "admin": ADB Free
# rejects a password containing the admin username, but reports it with the
# same generic length/complexity message as an actually-too-weak password --
# verified empirically, cost real debugging time to notice the pattern.
ADB_ADMIN_PASSWORD="LoggerFreshPwd1"
ADB_WALLET_PASSWORD="LoggerWalletPwd1"
ADB_WORKLOAD_TIER="low"
ADB_SQL_TLS_PORT=15211
ADB_MTLS_PORT=15212
ADB_HTTPS_PORT=15213
ADB_MONGO_PORT=15214

TOTAL_PASS=0
TOTAL_FAIL=0
STATE_DIR=""
BASELINE_INSTANCE=""
BASELINE_CONTAINER=""
APEX_INSTANCE=""
APEX_CONTAINER=""
BASELINE_PORT=""
APEX_ADMIN_CONN=""
BASELINE_CREATED=0
APEX_CREATED=0
BASELINE_SUITE_PID=""
APEX_SUITE_PID=""

usage() {
  cat <<'EOF'
Usage:
  tests/run-tests-fresh.sh [options]

Options:
  --version VERSION        Logger version used for the current artifact build.
  --release-zip PATH       Test one trusted ZIP and PATH.sha256 across providers.
  --prefix PREFIX          Prefix for temporary users and tablespaces.
  --output-dir DIR         Directory for the generated manifests and logs.
  --scenario NAME          Scenario to run: A, B or all. Default: all.
  --keep-container         Leave the temporary Oracle containers running.
  --keep-env               Keep the temporary test environments inside them.
  --reuse-existing         Reuse existing baseline/APEX containers if present.
  --no-apex                Skip the APEX-enabled container.
  --adb, --apex-only       Run only Oracle ADB Free with APEX.
  --full-matrix            Run A and B in parallel on both database providers.
  --help                   Show this help text.

Oracle Free is the default. Use --full-matrix to include ADB Free.
Select images with LOGGER_FREE_IMAGE and LOGGER_ADB_FREE_IMAGE.
With --reuse-existing it reuses a running container of the same instance
instead of replacing it. Both runs delegate to tests/run-tests.sh.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release-zip)
      RELEASE_ZIP="${2:?Missing release ZIP}"
      shift 2 ;;
    --version)
      VERSION="${2:?Missing value for $1}"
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
    --scenario)
      SCENARIO="${2:?Missing value for $1}"
      shift 2
      ;;
    --keep-container)
      KEEP_CONTAINER=1
      shift
      ;;
    --keep-env)
      KEEP_ENV=1
      shift
      ;;
    --reuse-existing)
      REUSE_EXISTING=1
      shift
      ;;
    --no-apex)
      NO_APEX_REQUESTED=1
      RUN_APEX=0
      shift
      ;;
    --adb|--apex-only)
      RUN_APEX=1
      RUN_BASELINE=0
      shift
      ;;
    --full-matrix)
      RUN_APEX=1
      FULL_MATRIX=1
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

if (( NO_APEX_REQUESTED && ! RUN_BASELINE )); then
  echo 'Cannot combine --no-apex with --adb or --apex-only.' >&2
  exit 2
fi

if [[ ! $VERSION =~ ^[0-9]{2}\.[0-9]+\.[0-9]+$ ]]; then
  printf "Invalid --version '%s'. Expected YY.N.patch.\n" "$VERSION" >&2
  exit 2
fi

if [ "$REUSE_EXISTING" -eq 1 ]; then
  KEEP_CONTAINER=1
fi

for cmd in podman bash; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    printf 'Required command not found in PATH: %s\n' "$cmd" >&2
    exit 2
  fi
done

oracle_sql_cmd >/dev/null || exit 2

PREFIX="$(sanitize_prefix "${PREFIX:-LG$(date '+%m%d%H%M%S')}")"
OUTPUT_DIR="${OUTPUT_DIR:-$SCRIPT_DIR/tmp/$PREFIX}"
STATE_DIR="$OUTPUT_DIR/state"
BASELINE_INSTANCE="plsql-logger-test-${PREFIX}-noapex"
BASELINE_CONTAINER="$BASELINE_INSTANCE"
APEX_INSTANCE="plsql-logger-test-${PREFIX}-apex"
APEX_CONTAINER="$APEX_INSTANCE"
LOGGER_TEST_RUN_TIMESTAMP="${LOGGER_TEST_RUN_TIMESTAMP:-$(date '+%Y-%m-%d_%H-%M-%S')}"
export LOGGER_TEST_RUN_TIMESTAMP
LOG_DIR="$SCRIPT_DIR/logs"
LOG_FILE="$LOG_DIR/${LOGGER_TEST_RUN_TIMESTAMP}_fresh.log"
LOGGER_TEST_TIMING_LOG="$OUTPUT_DIR/timings.log"
export LOGGER_TEST_TIMING_LOG
mkdir -p "$OUTPUT_DIR" "$LOG_DIR" "$STATE_DIR"
: >"$LOGGER_TEST_TIMING_LOG"
exec > >(tee "$LOG_FILE") 2>&1
printf 'Logging to %s\n' "$LOG_FILE"
printf 'Timing log: %s\n' "$LOGGER_TEST_TIMING_LOG"
printf 'Using prefix %s\n' "$PREFIX"
FRESH_STARTED=$(date +%s)
timing_event "fresh run started prefix=$PREFIX"

ROOT_WORK_DIR="$(mktemp -d)"
cleanup() {
  # Do not remove containers or the temporary log directory while a provider
  # start process can still be using them (for example after Ctrl-C).
  local status=$? start_pid secret_file
  for start_pid in "${BASELINE_START_PID:-}" "${APEX_START_PID:-}" \
    "${BASELINE_SUITE_PID:-}" "${APEX_SUITE_PID:-}"; do
    if [ -n "$start_pid" ] && kill -0 "$start_pid" 2>/dev/null; then
      kill "$start_pid" 2>/dev/null || true
      wait "$start_pid" 2>/dev/null || true
    fi
  done
  for secret_file in "${BASELINE_ORACLE_PWD_FILE:-}" \
    "${APEX_ADMIN_PWD_FILE:-}" "${APEX_WALLET_PWD_FILE:-}"; do
    [ -z "$secret_file" ] || rm -f "$secret_file"
  done
  # A start may finish while the other provider is still booting. Markers
  # ensure interrupted runs clean up every successfully started container.
  [ ! -f "$ROOT_WORK_DIR/baseline-started" ] || BASELINE_CREATED=1
  [ ! -f "$ROOT_WORK_DIR/apex-started" ] || APEX_CREATED=1
  rm -rf "$ROOT_WORK_DIR"
  if [ "$KEEP_CONTAINER" -eq 0 ]; then
    if [ "$BASELINE_CREATED" -eq 1 ]; then
      oracle_container free rm --instance "$BASELINE_INSTANCE" --port "$BASELINE_DEFAULT_PORT" >/dev/null || {
        echo 'Oracle Free cleanup failed' >&2
        status=1
      }
    fi
    if [ "$APEX_CREATED" -eq 1 ]; then
      oracle_container adb-free rm --instance "$APEX_INSTANCE" \
        --sql-tls-port "$ADB_SQL_TLS_PORT" --mtls-port "$ADB_MTLS_PORT" \
        --https-port "$ADB_HTTPS_PORT" --mongo-port "$ADB_MONGO_PORT" >/dev/null || {
        echo 'ADB Free cleanup failed' >&2
        status=1
      }
    fi
  else
    if [ "$BASELINE_CREATED" -eq 1 ] && [ "$APEX_CREATED" -eq 0 ]; then
      printf 'Container kept running: %s (port %s)\n' "$BASELINE_CONTAINER" "$BASELINE_PORT"
    elif [ "$BASELINE_CREATED" -eq 0 ] && [ "$APEX_CREATED" -eq 1 ]; then
      printf 'Container kept running: %s (SQL port %s)\n' "$APEX_CONTAINER" "$ADB_SQL_TLS_PORT"
    elif [ "$BASELINE_CREATED" -eq 1 ] && [ "$APEX_CREATED" -eq 1 ]; then
      printf 'Containers kept running: %s (port %s) and %s (SQL port %s)\n' \
        "$BASELINE_CONTAINER" "$BASELINE_PORT" "$APEX_CONTAINER" "$ADB_SQL_TLS_PORT"
    fi
  fi
  exit "$status"
}
trap cleanup EXIT
if [[ -n $RELEASE_ZIP ]]; then
  . "$SCRIPT_DIR/lib/artifact.sh"
  prepare_release "$RELEASE_ZIP" "$VERSION" "$ROOT_WORK_DIR/prepared"
fi

# The ADB readiness probe checks HTTPS/ORDS and TLS, followed by real SQL
# connectivity -- "ready" can still mean the SQL/TLS listener resets new
# connections for a bit longer (observed: ORA-17002 connection reset right
# after "endpoints are ready", both on provisioning and on the subsequent
# cleanup connect). Retry a real SQL connect before trusting readiness.
wait_for_sql_connectivity() {
  local admin_conn="$1" label="$2"
  local attempt logfile
  logfile="$(mktemp)"
  for (( attempt=1; attempt<=20; attempt++ )); do
    if check_connect "$admin_conn" "$logfile"; then
      rm -f "$logfile"
      return 0
    fi
    sleep 3
  done
  printf 'Warning: %s did not accept a SQL connection after 60s past "ready"; aborting this run.\n' "$label"
  cat "$logfile" >&2
  rm -f "$logfile"
  return 1
}

run_suite() {
  local label="$1" admin_conn="$2" suffix="$3" suite_scenario="${4:-$SCENARIO}"
  local run_prefix="${PREFIX}_${suffix}"
  local run_output_dir="$OUTPUT_DIR/$suffix"
  local run_args started rc
  mkdir -p "$run_output_dir"
  rm -f -- "$run_output_dir/suite_results.txt"

  started=$(date +%s)
  timing_event "$suffix suite started scenario=$suite_scenario"
  printf 'Running %s suite...\n' "$label"
  run_args=(
    --version "$VERSION"
    --prefix "$run_prefix"
    --output-dir "$run_output_dir"
    --run-label "$suffix"
    --scenario "$suite_scenario"
  )
  if [[ -n $RELEASE_ZIP ]]; then
    run_args+=(--prepared-artifact "$ROOT_WORK_DIR/prepared")
  else
    run_args+=(--artifact-dir "$OUTPUT_DIR/current-artifact/$LOGGER_TEST_RUN_TIMESTAMP" --keep-artifact)
  fi
  if [ "$KEEP_ENV" -eq 1 ]; then
    run_args+=(--keep-env)
  fi
  if [ "$FULL_MATRIX" -eq 1 ]; then
    run_args+=(--full-matrix)
  fi

  rc=0
  LOGGER_ADMIN_CONNECT="$admin_conn" "$SCRIPT_DIR/run-tests.sh" "${run_args[@]}" || rc=$?
  timing_event "$suffix suite finished rc=$rc elapsed=$(( $(date +%s) - started ))s"
  return "$rc"
}


# Start both database providers concurrently. Their independent test suites also
# run concurrently below; each full-matrix suite then splits into A and B.
BASELINE_START_PID=""
APEX_START_PID=""

if [ "$RUN_BASELINE" -eq 1 ]; then
  timing_event "no_apex provider start requested"
  BASELINE_BOOT_STARTED=$(date +%s)
  printf 'Starting baseline database using the official Oracle Free image (instance %s, port %s)...\n' \
    "$BASELINE_INSTANCE" "$BASELINE_DEFAULT_PORT"
  BASELINE_PROVIDER_ARGS=(--instance "$BASELINE_INSTANCE" --port "$BASELINE_DEFAULT_PORT")
  if [ "$REUSE_EXISTING" -ne 1 ]; then
    BASELINE_PROVIDER_ARGS+=(--replace)
  fi
  BASELINE_ORACLE_PWD_FILE="$(mktemp)"
  printf '%s' "$ORACLE_PASSWORD" >"$BASELINE_ORACLE_PWD_FILE"
  oracle_container free start "${BASELINE_PROVIDER_ARGS[@]}" \
    --oracle-password-file "$BASELINE_ORACLE_PWD_FILE" \
    --started-file "$ROOT_WORK_DIR/baseline-started" \
    >"$ROOT_WORK_DIR/baseline-start.log" 2>&1 &
  BASELINE_START_PID=$!
fi

if [ "$RUN_APEX" -eq 1 ]; then
  timing_event "apex provider start requested"
  APEX_BOOT_STARTED=$(date +%s)
  printf 'Starting APEX database using the official Oracle ADB Free image (instance %s, SQL port %s)...\n' \
    "$APEX_INSTANCE" "$ADB_SQL_TLS_PORT"
  APEX_PROVIDER_ARGS=(
    --instance "$APEX_INSTANCE"
    --sql-tls-port "$ADB_SQL_TLS_PORT" --mtls-port "$ADB_MTLS_PORT"
    --https-port "$ADB_HTTPS_PORT" --mongo-port "$ADB_MONGO_PORT"
  )
  if [ "$REUSE_EXISTING" -ne 1 ]; then
    APEX_PROVIDER_ARGS+=(--replace)
  fi
  APEX_ADMIN_PWD_FILE="$(mktemp)"
  APEX_WALLET_PWD_FILE="$(mktemp)"
  printf '%s' "$ADB_ADMIN_PASSWORD" >"$APEX_ADMIN_PWD_FILE"
  printf '%s' "$ADB_WALLET_PASSWORD" >"$APEX_WALLET_PWD_FILE"
  oracle_container adb-free start "${APEX_PROVIDER_ARGS[@]}" \
    --admin-password-file "$APEX_ADMIN_PWD_FILE" \
    --wallet-password-file "$APEX_WALLET_PWD_FILE" \
    --started-file "$ROOT_WORK_DIR/apex-started" \
    >"$ROOT_WORK_DIR/apex-start.log" 2>&1 &
  APEX_START_PID=$!
fi

START_FAILURE=0
if [ -n "$BASELINE_START_PID" ]; then
  if wait "$BASELINE_START_PID"; then BASELINE_CREATED=1; else START_FAILURE=1; fi
  cat "$ROOT_WORK_DIR/baseline-start.log"
  rm -f "$BASELINE_ORACLE_PWD_FILE"
fi
if [ -n "$APEX_START_PID" ]; then
  if wait "$APEX_START_PID"; then APEX_CREATED=1; else START_FAILURE=1; fi
  cat "$ROOT_WORK_DIR/apex-start.log"
  rm -f "$APEX_ADMIN_PWD_FILE" "$APEX_WALLET_PWD_FILE"
fi
[ "$START_FAILURE" -eq 0 ] || exit 1

baseline_rc=0 apex_rc=0
[ "$RUN_BASELINE" -eq 0 ] || mkdir -p "$OUTPUT_DIR/no_apex"
[ "$RUN_APEX" -eq 0 ] || mkdir -p "$OUTPUT_DIR/apex"

if [ "$RUN_BASELINE" -eq 1 ]; then
  timing_event "no_apex provider wait started"
  oracle_container free wait --instance "$BASELINE_INSTANCE" --port "$BASELINE_DEFAULT_PORT"
  # metadata prints shell-compatible KEY=value lines (%q-quoted); safe to eval.
  eval "$(oracle_container free metadata --instance "$BASELINE_INSTANCE" --port "$BASELINE_DEFAULT_PORT")"
  BASELINE_CONTAINER="$ORACLE_CONTAINER_NAME"
  BASELINE_PORT="$ORACLE_PORT"
  BASELINE_ADMIN_CONN="sys/$ORACLE_PASSWORD@//$ORACLE_HOST:$ORACLE_PORT/$ORACLE_SERVICE as sysdba"
  timing_event "no_apex provider ready elapsed=$(( $(date +%s) - BASELINE_BOOT_STARTED ))s"
  run_suite "baseline (no APEX)" "$BASELINE_ADMIN_CONN" "no_apex" \
    > >(sed -u '/^\[NO_APEX\//! s|^|[NO_APEX] |' | tee "$OUTPUT_DIR/no_apex/provider.log") 2>&1 &
  BASELINE_SUITE_PID=$!
fi

if [ "$RUN_APEX" -eq 1 ]; then
  timing_event "apex provider wait started"
  oracle_container adb-free wait --instance "$APEX_INSTANCE" \
    --sql-tls-port "$ADB_SQL_TLS_PORT" --mtls-port "$ADB_MTLS_PORT" \
    --https-port "$ADB_HTTPS_PORT" --mongo-port "$ADB_MONGO_PORT"
  # metadata prints shell-compatible KEY=value lines (%q-quoted); safe to eval.
  eval "$(oracle_container adb-free metadata --instance "$APEX_INSTANCE" \
    --sql-tls-port "$ADB_SQL_TLS_PORT" --mtls-port "$ADB_MTLS_PORT" \
    --https-port "$ADB_HTTPS_PORT" --mongo-port "$ADB_MONGO_PORT")"
  APEX_CONTAINER="$ADB_CONTAINER_NAME"
  # The SQL port maps to the TLS listener at container port 1522. Extract
  # the container's own auto-login wallet for the TLS trust material; no
  # OCI-style wallet download is needed for this local/dev image.
  APEX_WALLET_DIR="$ROOT_WORK_DIR/apex-wallet"
  mkdir -p "$APEX_WALLET_DIR"
  podman cp "$APEX_CONTAINER:/u01/app/oracle/wallets/tls_wallet/." "$APEX_WALLET_DIR/"
  # The DN check stays off for this disposable container on 127.0.0.1.
  APEX_ADMIN_CONN="admin/$ADB_ADMIN_PASSWORD@tcps://$ADB_HOST:$ADB_SQL_TLS_PORT/${ADB_DATABASE_NAME}_${ADB_WORKLOAD_TIER}.adb.oraclecloud.com?ssl_server_dn_match=no"
  # Scoped to APEX-specific calls only (not exported globally) so the
  # baseline (Oracle Free) connection below never sees an unrelated
  # TNS_ADMIN pointed at the ADB wallet.
  TNS_ADMIN="$APEX_WALLET_DIR" wait_for_sql_connectivity "$APEX_ADMIN_CONN" "APEX database (Oracle ADB Free)"
  timing_event "apex provider ready elapsed=$(( $(date +%s) - APEX_BOOT_STARTED ))s"
  TNS_ADMIN="$APEX_WALLET_DIR" run_suite "APEX-enabled" "$APEX_ADMIN_CONN" "apex" "$SCENARIO" \
    > >(sed -u '/^\[APEX\//! s|^|[APEX] |' | tee "$OUTPUT_DIR/apex/provider.log") 2>&1 &
  APEX_SUITE_PID=$!
fi

if [ -n "$BASELINE_SUITE_PID" ]; then
  wait "$BASELINE_SUITE_PID" || baseline_rc=$?
  BASELINE_SUITE_PID=""
fi
if [ -n "$APEX_SUITE_PID" ]; then
  wait "$APEX_SUITE_PID" || apex_rc=$?
  APEX_SUITE_PID=""
fi

for suffix in no_apex apex; do
  if { [ "$suffix" = no_apex ] && [ "$RUN_BASELINE" -eq 0 ]; } || \
     { [ "$suffix" = apex ] && [ "$RUN_APEX" -eq 0 ]; }; then
    continue
  fi
  results_file="$OUTPUT_DIR/$suffix/suite_results.txt"
  if [[ $suffix == apex ]]; then
    add_suite_result "$results_file" "$apex_rc"
  else
    add_suite_result "$results_file" "$baseline_rc"
  fi
done

FRESH_ELAPSED=$(( $(date +%s) - FRESH_STARTED ))
timing_event "fresh run finished pass=$TOTAL_PASS fail=$TOTAL_FAIL elapsed=${FRESH_ELAPSED}s"
printf '%.0s─' {1..76}; printf '\n'
printf 'Combined results: %s passed, %s failed (elapsed: %dm %ds)\n' \
  "$TOTAL_PASS" "$TOTAL_FAIL" "$((FRESH_ELAPSED / 60))" "$((FRESH_ELAPSED % 60))"
printf '%.0s─' {1..76}; printf '\n'
printf 'Fresh wrapper finished.\n'
[ "$TOTAL_FAIL" -eq 0 ]

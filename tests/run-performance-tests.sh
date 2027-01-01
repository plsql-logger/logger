#!/usr/bin/env bash
# tests/run-performance-tests.sh — Performance-only Logger test pipeline.
#
# The database lifecycle is intentionally external. Use this runner against an
# existing database, or use run-performance-tests-fresh.sh for a disposable
# Oracle Free container.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_LOG_DIR="$SCRIPT_DIR/logs"
_LOG_FILE="$_LOG_DIR/performance_$(date '+%Y-%m-%d_%H-%M-%S')_$$.log"

ADMIN_CONNECT=""
VERSION="$(<"$SCRIPT_DIR/../VERSION")"
PREFIX=""
OUTPUT_DIR=""
PERF_USERS=4
PERF_ITERATIONS=1000
KEEP_ENV=0
SCHEMA_CONNECT=""
PREPARED=""
RELEASE_ZIP=""
SNAPSHOT=""
PERF_HIGHLIGHT_PCT=10
PERF_BUCKETS=10
PERF_WORKLOADS=(debug_plain info_params error_stack timer_no_table mixed_write scope_filtered suppressed)
PERF_WARMUP_ITERATIONS=1000

usage() {
  cat <<'EOF'
Usage:
  tests/run-performance-tests.sh --connect "<empty-schema-connection>" [options]
  tests/run-performance-tests.sh --admin-connect "<admin-connection>" [options]

Choose one:
  --connect STRING         Concurrent sessions in one empty disposable schema.
  --admin-connect STRING   SYSDBA or admin connection with provisioning rights.

Options:
  --version VERSION        Current artifact version. Default: repository VERSION.
  --release-zip PATH      Use a trusted ZIP and PATH.sha256 instead of building.
  --prepared-artifact DIR Reuse a verified snapshot made by the test harness.
  --prefix PREFIX          Prefix for temporary users and tablespaces.
  --output-dir DIR         Directory for manifests, work files, and logs.
  --users COUNT            Concurrent consumers per workload. Default: 4.
  --iterations COUNT       Iterations per consumer and workload. Default: 1000.
  --buckets COUNT          Split each worker run into COUNT equal timing
                           segments to expose intra-run drift. Default: 10.
                           Use 1 to report only the run total.
  --warmup-iterations N    Discarded warm-up iterations per workload before the
                           measured run (primes Oracle caches). 0 disables.
                           Default: 1000.
  --keep-env               Keep temporary database users and tablespaces.
  --help                   Show this help text.

Measure the current build only. Use --admin-connect for separate consumer users.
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
    --release-zip)
      RELEASE_ZIP="${2:?Missing release ZIP}"
      shift 2 ;;
    --prepared-artifact)
      PREPARED="${2:?Missing prepared artifact}"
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
    --users)
      PERF_USERS="${2:?Missing value for $1}"
      shift 2
      ;;
    --iterations)
      PERF_ITERATIONS="${2:?Missing value for $1}"
      shift 2
      ;;
    --buckets)
      PERF_BUCKETS="${2:?Missing value for $1}"
      shift 2
      ;;
    --warmup-iterations)
      PERF_WARMUP_ITERATIONS="${2:?Missing value for $1}"
      shift 2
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
if [[ -z "$ADMIN_CONNECT$SCHEMA_CONNECT" || ( -n "$ADMIN_CONNECT" && -n "$SCHEMA_CONNECT" ) ]]; then
  usage >&2
  exit 2
fi
if [[ ! $VERSION =~ ^[0-9]{2}\.[0-9]+\.[0-9]+$ ]]; then
  printf "Invalid --version '%s'. Expected YY.N.patch.\n" "$VERSION" >&2
  exit 2
fi

case "$PERF_USERS" in
  ''|*[!0-9]*) printf 'Invalid --users value: %s\n' "$PERF_USERS" >&2; exit 1 ;;
esac
case "$PERF_ITERATIONS" in
  ''|*[!0-9]*) printf 'Invalid --iterations value: %s\n' "$PERF_ITERATIONS" >&2; exit 1 ;;
esac
[ "$PERF_USERS" -gt 0 ] || { printf -- '--users must be > 0\n' >&2; exit 1; }
[ "$PERF_ITERATIONS" -gt 0 ] || { printf -- '--iterations must be > 0\n' >&2; exit 1; }
case "$PERF_BUCKETS" in
  ''|*[!0-9]*) printf 'Invalid --buckets value: %s\n' "$PERF_BUCKETS" >&2; exit 1 ;;
esac
[ "$PERF_BUCKETS" -gt 0 ] || { printf -- '--buckets must be > 0\n' >&2; exit 1; }
case "$PERF_WARMUP_ITERATIONS" in
  ''|*[!0-9]*) printf 'Invalid --warmup-iterations value: %s\n' "$PERF_WARMUP_ITERATIONS" >&2; exit 1 ;;
esac

REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
. "$SCRIPT_DIR/lib/admin_env.sh"
. "$SCRIPT_DIR/lib/harness.sh"
. "$SCRIPT_DIR/lib/sqlplus.sh"

SQL_CLI="$(oracle_sql_cmd)" || exit 2

PREFIX="$(sanitize_prefix "${PREFIX:-LGP$(date '+%m%d%H%M%S')}")"
OUTPUT_DIR="${OUTPUT_DIR:-$SCRIPT_DIR/tmp/$PREFIX/performance}"
WORK_DIR="$OUTPUT_DIR/work"
ENV_DIR="$OUTPUT_DIR/environment"
_LOG_DIR="$OUTPUT_DIR/logs"
mkdir -p "$_LOG_DIR" "$WORK_DIR" "$ENV_DIR"
_LOG_FILE="$_LOG_DIR/performance_$(date '+%Y-%m-%d_%H-%M-%S').log"
exec > >(tee "$_LOG_FILE") 2>&1
printf 'Logging to %s\n' "$_LOG_FILE"
CURRENT_ARTIFACT_ROOT="$WORK_DIR/current-artifact"
CURRENT_ARTIFACT_DIR="$CURRENT_ARTIFACT_ROOT/$VERSION"
CURRENT_ARTIFACT_ZIP="$CURRENT_ARTIFACT_ROOT/logger_$VERSION.zip"

PASS_COUNT=0
FAIL_COUNT=0
RESULTS=()
PHASE_TIMINGS=()
TIMINGS_FILE="$WORK_DIR/timings.tsv"
: > "$TIMINGS_FILE"
BUCKET_DRIFT_FILE="$WORK_DIR/bucket_drift.tsv"
: > "$BUCKET_DRIFT_FILE"
PROVISIONED=0
EFFECTIVE_ADMIN_CONNECT="$ADMIN_CONNECT"
cleanup() {
  if [[ -n $SNAPSHOT ]]; then rm -rf -- "$SNAPSHOT"; fi
  if [[ $PROVISIONED == 1 && $KEEP_ENV == 0 ]]; then
    printf 'Cleaning up performance schemas...\n'
    if ! LOGGER_ADMIN_CONNECT="$ADMIN_CONNECT" "$SCRIPT_DIR/cleanup-test-env.sh" \
      --prefix "$PREFIX" --output-dir "$ENV_DIR"; then
      echo "Performance cleanup failed. Retained manifest in $ENV_DIR." >&2
      exit 1
    fi
  fi
}
trap cleanup EXIT
if [[ -n $RELEASE_ZIP$PREPARED ]]; then
  . "$SCRIPT_DIR/lib/artifact.sh"
  select_release
  CURRENT_ARTIFACT_DIR="$PREPARED/extracted"
  if [[ -n $SCHEMA_CONNECT ]]; then require_empty_schema "$SCHEMA_CONNECT"; fi
fi

# The manifest lists every account that cleanup may drop.
track_user() { printf 'PERF_CREATED+=(%q)\n' "$1" >>"$ENV_DIR/test-env.manifest"; }

create_user() {
  local script="$1" user="$2" pwd="$3"
  log "Creating user $user..."
  log "Bootstrap script: $script"
  create_user_tracked "$user" "$_LOG_DIR/create_$user.log" \
    run_sql_script "$EFFECTIVE_ADMIN_CONNECT" "$script" \
    "$user" "$DATA_TABLESPACE" "$TEMP_TABLESPACE" "$pwd"
}

create_consumer_user() {
  local user="$1" pwd="$2"
  log "Creating consumer user $user..."
  create_user_tracked "$user" "$_LOG_DIR/create_$user.log" \
    run_sql_script "$EFFECTIVE_ADMIN_CONNECT" "$REPO_ROOT/tests/lib/create_consumer_user.sql" \
    "$user" "$pwd" "$DATA_TABLESPACE" "$TEMP_TABLESPACE"
}

run_build() {
  log "Building current version $VERSION..."
  mkdir -p "$CURRENT_ARTIFACT_ROOT"
  (cd "$REPO_ROOT/build" && LOGGER_CONNECT="$BUILD_CONN" bash build.sh -v "$VERSION" \
    --output-zip "$CURRENT_ARTIFACT_ZIP" \
    --output-dir "$CURRENT_ARTIFACT_DIR")
}

install_owner() {
  local conn="$OWNER_CONN"
  log "Installing current build $VERSION..."
  sql_exec "$conn" "$CURRENT_ARTIFACT_DIR/logger_install.sql"
  sql_client "$conn" <<SQLEOF
WHENEVER SQLERROR EXIT FAILURE
BEGIN
  logger.set_level(logger.g_debug);
END;
/
EXIT
SQLEOF
}

grant_consumer() {
  local owner="$1" owner_pwd="$2" consumer="$3" consumer_pwd="$4"
  local owner_conn consumer_conn
  owner_conn="$(build_user_connect "$owner" "$owner_pwd" "$LOCATOR")"
  consumer_conn="$(build_user_connect "$consumer" "$consumer_pwd" "$LOCATOR")"

  create_consumer_user "$consumer" "$consumer_pwd"

  sql_client "$owner_conn" <<SQLEOF
WHENEVER SQLERROR EXIT FAILURE
BEGIN
  FOR r IN (
    SELECT object_name, object_type
    FROM user_objects
    WHERE object_name IN (
      'LOGGER',
      'LOGGER_LOGS',
      'LOGGER_PREFS',
      'LOGGER_LOGS_5_MIN',
      'LOGGER_LOGS_60_MIN',
      'LOGGER_LOGS_TERSE'
    )
    AND object_type IN ('PACKAGE', 'TABLE', 'VIEW')
  ) LOOP
    IF r.object_type = 'PACKAGE' THEN
      EXECUTE IMMEDIATE 'GRANT EXECUTE ON ' || r.object_name || ' TO $consumer';
    ELSE
      EXECUTE IMMEDIATE 'GRANT READ ON ' || r.object_name || ' TO $consumer';
    END IF;
  END LOOP;
END;
/
EXIT
SQLEOF

  sql_client "$consumer_conn" <<SQLEOF
WHENEVER SQLERROR EXIT FAILURE
BEGIN
  FOR r IN (
    SELECT object_name
    FROM all_objects
    WHERE owner = UPPER('$owner')
      AND object_name IN (
        'LOGGER',
        'LOGGER_LOGS',
        'LOGGER_PREFS',
        'LOGGER_LOGS_5_MIN',
        'LOGGER_LOGS_60_MIN',
        'LOGGER_LOGS_TERSE'
      )
      AND object_type IN ('PACKAGE', 'TABLE', 'VIEW')
  ) LOOP
    EXECUTE IMMEDIATE 'CREATE OR REPLACE SYNONYM ' || r.object_name || ' FOR $owner.' || r.object_name;
  END LOOP;
END;
/
EXIT
SQLEOF
}

run_worker() {
  local version_key="$1" workload="$2" worker="$3" conn="$4" result_file="$5" log_file="$6"
  local rc=0 out elapsed rows
  rows=$(expected_rows_per_worker "$workload")
  out=$(sql_capture "$conn" "$SCRIPT_DIR/logger_performance_workload.sql" "$version_key" "$worker" "$PERF_ITERATIONS" "$workload" "$PERF_BUCKETS") || rc=$?
  printf '%s\n' "$out" > "$log_file"
  elapsed=$(printf '%s\n' "$out" | sed -n 's/^PERF_WORKER_RESULT .*elapsed_seconds=\([0-9.]*\).*/\1/p' | tail -1)
  [[ "$elapsed" =~ ^[0-9]+([.][0-9]+)?$ ]] || rc=1
  printf 'version=%s workload=%s worker=%s rc=%s iterations=%s expected_rows=%s elapsed_seconds=%s\n' \
    "$version_key" "$workload" "$worker" "$rc" "$PERF_ITERATIONS" "$rows" "${elapsed:-NA}" > "$result_file"
  return "$rc"
}

expected_rows_per_worker() {
  local workload="$1"
  case "$workload" in
    debug_plain|info_params|error_stack)
      printf '%s\n' "$PERF_ITERATIONS"
      ;;
    timer_no_table|scope_filtered|suppressed)
      printf '0\n'
      ;;
    mixed_write)
      printf '%s\n' "$((PERF_ITERATIONS * 2 + PERF_ITERATIONS / 10 + PERF_ITERATIONS / 25))"
      ;;
    *)
      die "Unknown performance workload: $workload"
      ;;
  esac
}

verify_totals() {
  local version_key="$VERSION" owner_conn="$OWNER_CONN"
  local -A checked=()
  local query="" workload
  for workload in "${PERF_WORKLOADS[@]}"; do
    [ -n "$query" ] && query+=$'\nUNION ALL\n'
    query+="SELECT '$workload' workload, COUNT(1) cnt FROM logger_logs WHERE scope LIKE 'perf/$version_key/$workload/worker-%'"
  done

  local out
  out=$(sql_client "$owner_conn" <<SQLEOF
WHENEVER SQLERROR EXIT FAILURE
SET HEADING OFF FEEDBACK OFF VERIFY OFF PAGESIZE 0 LINESIZE 200
$query;
EXIT
SQLEOF
) || { fail "$version_key: row count query failed" "$out"; return; }

  # Parsed with `read` word-splitting, not tr -d, because this query returns
  # one "<workload> <count>" line per workload rather than a single scalar.
  local seen_workload actual expected_per_worker expected_total
  while read -r seen_workload actual; do
    [ -n "$seen_workload" ] || continue
    expected_per_worker=$(expected_rows_per_worker "$seen_workload")
    checked["$seen_workload"]=1
    expected_total=$((expected_per_worker * PERF_USERS))
    if [ "$actual" = "$expected_total" ]; then
      pass "$version_key/$seen_workload: logged $actual expected rows"
    else
      fail "$version_key/$seen_workload: logged $actual rows, expected $expected_total"
    fi
  done <<<"$out"
  for workload in "${PERF_WORKLOADS[@]}"; do
    [[ -n "${checked[$workload]:-}" ]] || fail "No row count for $workload"
  done
}

record_timing() {
  local version_key="$1" workload="$2" expected_rows_per_worker="$3"
  shift 3

  awk -v version="$version_key" -v workload="$workload" -v expected_rows="$expected_rows_per_worker" '
    BEGIN {
      count = 0;
      sum = 0;
      min = "";
      max = "";
    }
    {
      elapsed = "";
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^elapsed_seconds=/) {
          split($i, a, "=");
          elapsed = a[2];
        }
      }
      if (elapsed != "" && elapsed != "NA") {
        elapsed += 0;
        count++;
        sum += elapsed;
        if (min == "" || elapsed < min) min = elapsed;
        if (max == "" || elapsed > max) max = elapsed;
      }
    }
    END {
      if (count > 0) {
        avg = sum / count;
        avg_rows_per_second = (sum == 0 ? 0 : expected_rows * count / sum);
        printf "%s\t%s\t%d\t%d\t%.6f\t%.6f\t%.6f\t%.6f\t%.1f\n",
          workload, version, count, expected_rows, min, avg, max, sum, avg_rows_per_second;
      }
    }
  ' "$@" >> "$TIMINGS_FILE"
}

# Aggregate per-segment timings emitted by the workload SQL (PERF_BUCKET lines)
# across all workers of one version/workload. For each worker we take its first
# and last bucket; the means across workers and their relative drift expose
# whether a workload slows down (positive drift) as the run progresses.
record_bucket_drift() {
  local version_key="$1" workload="$2"
  shift 2
  [ "$PERF_BUCKETS" -gt 1 ] || return 0
  [ "$#" -gt 0 ] || return 0

  awk -v version="$version_key" -v workload="$workload" '
    /^PERF_BUCKET / {
      worker = ""; bucket = ""; elapsed = "";
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^worker=/)          { split($i, a, "="); worker = a[2]; }
        else if ($i ~ /^bucket=/)        { split($i, a, "="); bucket = a[2] + 0; }
        else if ($i ~ /^elapsed_seconds=/) { split($i, a, "="); elapsed = a[2] + 0; }
      }
      if (worker == "" || bucket == "") next;
      if (!(worker in first_b) || bucket < first_b[worker]) { first_b[worker] = bucket; first_e[worker] = elapsed; }
      if (!(worker in last_b)  || bucket > last_b[worker])  { last_b[worker]  = bucket; last_e[worker]  = elapsed; }
    }
    END {
      n = 0; sum_first = 0; sum_last = 0;
      for (w in first_b) { n++; sum_first += first_e[w]; sum_last += last_e[w]; }
      if (n > 0) {
        avg_first = sum_first / n;
        avg_last  = sum_last / n;
        drift = (avg_first == 0 ? 0 : (avg_last - avg_first) / avg_first * 100);
        printf "%s\t%s\t%d\t%.6f\t%.6f\t%.1f\n", workload, version, n, avg_first, avg_last, drift;
      }
    }
  ' "$@" >> "$BUCKET_DRIFT_FILE"
}

print_bucket_drift() {
  [ "$PERF_BUCKETS" -gt 1 ] || return 0
  [ -s "$BUCKET_DRIFT_FILE" ] || return 0

  LC_NUMERIC=C awk -F '\t' -v threshold_pct="$PERF_HIGHLIGHT_PCT" '
  BEGIN {
    print "Intra-run drift (mean first vs last bucket across workers):";
    printf "  %-14s %-8s %7s %12s %12s %10s\n",
      "workload", "version", "workers", "first_bkt_s", "last_bkt_s", "drift_%";
  }
  {
    printf "  %-14s %-8s %7d %12.6f %12.6f %+9.1f%s\n",
      $1, $2, $3, $4, $5, $6, ((($6 + 0) >= threshold_pct) ? "  <-- slows down" : "");
  }
  ' "$BUCKET_DRIFT_FILE"
}

run_workload() {
  local version_key="$VERSION" workload="$1" i
  local pids=()
  local result_files=()
  local log_files=()
  local expected_per_worker
  expected_per_worker=$(expected_rows_per_worker "$workload")

  log "Running $version_key/$workload with $PERF_USERS users x $PERF_ITERATIONS iterations..."
  for i in $(seq 1 "$PERF_USERS"); do
    local suffix result_file log_file conn
    suffix=$(printf '%02d' "$i")
    conn="$(worker_connect "$suffix")"
    result_file="$WORK_DIR/${version_key}_${workload}_worker_${suffix}.result"
    log_file="$_LOG_DIR/perf_${version_key}_${workload}_worker_${suffix}.log"
    result_files+=("$result_file")
    log_files+=("$log_file")
    run_worker "$version_key" "$workload" "$suffix" "$conn" "$result_file" "$log_file" &
    pids+=("$!")
  done

  local failed=0 pid
  for pid in "${pids[@]}"; do
    wait "$pid" || failed=$((failed+1))
  done

  local file
  for file in "${result_files[@]}"; do
    [ -f "$file" ] && printf '  %s\n' "$(cat "$file")"
  done

  record_timing "$version_key" "$workload" "$expected_per_worker" "${result_files[@]}"
  record_bucket_drift "$version_key" "$workload" "${log_files[@]}"

  if [ "$failed" -eq 0 ]; then
    pass "$version_key/$workload: all workers completed"
  else
    fail "$version_key/$workload: $failed workers failed"
  fi
}

worker_connect() {
  if [[ -n "$SCHEMA_CONNECT" ]]; then
    printf '%s' "$SCHEMA_CONNECT"
  else
    build_user_connect "${PERF_CURRENT_USER}_U$1" "${PERF_CURRENT_USER}_U${1}_Pwd_1" "$LOCATOR"
  fi
}

warmup() {
  local version_key="$VERSION" conn
  [ "$PERF_WARMUP_ITERATIONS" -gt 0 ] || return 0
  conn="$(worker_connect 01)"
  log "Warm-up for $version_key: $PERF_WARMUP_ITERATIONS iterations/workload (discarded)..."
  sql_capture "$conn" "$SCRIPT_DIR/logger_performance_warmup.sql" \
    "$version_key" "$PERF_WARMUP_ITERATIONS" >"$_LOG_DIR/warmup.log"
}

setup_consumers() {
  local version_key="$1" owner="$2" owner_pwd="$3"
  local i suffix

  log "Creating $PERF_USERS consumers for $version_key..."
  for i in $(seq 1 "$PERF_USERS"); do
    suffix=$(printf '%02d' "$i")
    grant_consumer "$owner" "$owner_pwd" "${owner}_U$suffix" "${owner}_U${suffix}_Pwd_1"
  done
}

TEST_START_TS=$(date +%s)
log "plsql-logger performance test — current version $VERSION — $(date)"
log "Concurrency: $PERF_USERS sessions; iterations: $PERF_ITERATIONS per user"
log "Buckets: $PERF_BUCKETS per worker; warm-up: $PERF_WARMUP_ITERATIONS iterations/workload"
log "Workloads: ${PERF_WORKLOADS[*]}"
hr

if [[ -n "$SCHEMA_CONNECT" ]]; then
  OWNER_CONN="$SCHEMA_CONNECT"
  BUILD_CONN="$SCHEMA_CONNECT"
else
  _t=$(date +%s)
  LOGGER_ADMIN_CONNECT="$ADMIN_CONNECT" "$SCRIPT_DIR/provision-test-env.sh" \
    --prefix "$PREFIX" --output-dir "$ENV_DIR" --build-only
  # shellcheck disable=SC1090
  . "$ENV_DIR/test-env.manifest"
  PROVISIONED=1
  EFFECTIVE_ADMIN_CONNECT="${EFFECTIVE_ADMIN_CONNECT:-$ADMIN_CONNECT}"
  time_phase "environment provisioning" "$_t"
  BUILD_CONN="$(build_user_connect "$BUILD_USER" "$BUILD_PWD" "$LOCATOR")"
  PERF_CURRENT_USER="$(compose_test_name "$PREFIX" "PCUR")"
  PERF_CURRENT_PWD="$(compose_test_password "$PREFIX" "PCUR")"
  OWNER_CONN="$(build_user_connect "$PERF_CURRENT_USER" "$PERF_CURRENT_PWD" "$LOCATOR")"
fi

log_test_versions "${SCHEMA_CONNECT:-$EFFECTIVE_ADMIN_CONNECT}"
if [[ -z $PREPARED ]]; then
  _t=$(date +%s); run_build; time_phase "current build" "$_t"
  sha256sum "$CURRENT_ARTIFACT_ZIP"
fi

_t=$(date +%s)
if [[ -z "$SCHEMA_CONNECT" ]]; then
  create_user "$CURRENT_ARTIFACT_DIR/create_user.sql" "$PERF_CURRENT_USER" "$PERF_CURRENT_PWD"
fi
install_owner
if [[ -z "$SCHEMA_CONNECT" ]]; then
  setup_consumers "$VERSION" "$PERF_CURRENT_USER" "$PERF_CURRENT_PWD"
fi
time_phase "installation and consumer setup" "$_t"
_t=$(date +%s)
warmup
time_phase "warm-up" "$_t"
_t=$(date +%s)
for workload in "${PERF_WORKLOADS[@]}"; do
  if [[ "$workload" == suppressed ]]; then
    sql_exec "$OWNER_CONN" "$SCRIPT_DIR/sql/logger/set_pref.sql" LOGGER LEVEL ERROR
    if (( PERF_WARMUP_ITERATIONS > 0 )); then
      conn="$(worker_connect 01)"
      sql_exec "$conn" "$SCRIPT_DIR/logger_performance_workload.sql" "$VERSION-warmup" 00 "$PERF_WARMUP_ITERATIONS" suppressed 1
    fi
  fi
  run_workload "$workload"
  if [[ "$workload" == suppressed ]]; then
    sql_exec "$OWNER_CONN" "$SCRIPT_DIR/sql/logger/set_pref.sql" LOGGER LEVEL DEBUG
  fi
done
time_phase "measured workloads" "$_t"
verify_totals
if [[ -n "$SCHEMA_CONNECT" && "$KEEP_ENV" -eq 0 ]]; then
  sql_exec "$SCHEMA_CONNECT" "$CURRENT_ARTIFACT_DIR/uninstall_logger.sql"
fi

TEST_ELAPSED=$(( $(date +%s) - TEST_START_TS ))
hr
printf 'Phase timings:\n'
for t in "${PHASE_TIMINGS[@]}"; do
  printf '  %s\n' "$t"
done
hr
printf 'Workload timings (seconds per worker):\n'
awk -F '\t' 'BEGIN {print "workload     workers     min_s      avg_s      max_s"}
  {printf "%-14s %5d %10.6f %10.6f %10.6f\n", $1,$3,$5,$6,$7}' "$TIMINGS_FILE"
hr
print_bucket_drift
hr
printf 'Performance summary:\n'
for r in "${RESULTS[@]}"; do
  printf '  [%s]\n' "$r"
done
hr
printf 'Results: %s passed, %s failed  (elapsed: %dm %ds)\n' \
  "$PASS_COUNT" "$FAIL_COUNT" "$((TEST_ELAPSED / 60))" "$((TEST_ELAPSED % 60))"
hr

[ "$FAIL_COUNT" -eq 0 ]

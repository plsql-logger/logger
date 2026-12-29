#!/usr/bin/env bash
#
# Create or reuse one database directly from Oracle's Free image, then delegate
# performance testing to run-performance-tests.sh. The core runner never
# owns database lifecycle.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

. "$SCRIPT_DIR/lib/admin_env.sh"
. "$SCRIPT_DIR/lib/oracle_container.sh"

VERSION="$(<"$SCRIPT_DIR/../VERSION")"
PREFIX=""
OUTPUT_DIR=""
PERF_USERS=4
PERF_ITERATIONS=1000
PERF_BUCKETS=""
PERF_WARMUP_ITERATIONS=""
KEEP_CONTAINER=0
KEEP_ENV=0
REUSE_EXISTING=0

# Fixed on purpose. The container is disposable and listens on 127.0.0.1 only.
ORACLE_PASSWORD="Logger_Perf_1"
PORT=15220

CONTAINER_NAME=""
CONTAINER_CREATED=0

usage() {
  cat <<'EOF'
Usage:
  tests/run-performance-tests-fresh.sh [options]

Options:
  --version VERSION        Current artifact version. Default: repository VERSION.
  --prefix PREFIX          Prefix for container and temporary database objects.
  --output-dir DIR         Directory for state, manifests, work files, and logs.
  --users COUNT            Concurrent consumers per workload. Default: 4.
  --iterations COUNT       Iterations per consumer and workload. Default: 1000.
  --buckets COUNT          Timing segments per worker run (intra-run drift).
  --warmup-iterations N    Discarded warm-up iterations per workload (0 disables).
  --port PORT              Host listener port. Default: 15220.
  --reuse-existing         Reuse a running container of the same instance.
  --keep-container         Leave the Oracle container running after the test.
  --keep-env               Keep temporary users and tablespaces in the database.
  --help                   Show this help text.

Without --reuse-existing, an existing container of the same instance is
always replaced (fresh database each run); with it, a running container is
reused as-is, skipping the container start time on repeated runs.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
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
    --port)
      PORT="${2:?Missing value for $1}"
      shift 2
      ;;
    --reuse-existing)
      REUSE_EXISTING=1
      KEEP_CONTAINER=1
      shift
      ;;
    --keep-container)
      KEEP_CONTAINER=1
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

if [[ ! $VERSION =~ ^[0-9]{2}\.[0-9]+\.[0-9]+$ ]]; then
  printf "Invalid --version '%s'. Expected YY.N.patch.\n" "$VERSION" >&2
  exit 2
fi
for value_name in PERF_USERS PERF_ITERATIONS PORT; do
  value="${!value_name}"
  if [[ ! $value =~ ^[0-9]+$ ]] || [ "$value" -le 0 ]; then
    printf 'Invalid positive integer for %s: %s\n' "$value_name" "$value" >&2
    exit 2
  fi
done
for cmd in podman bash; do
  command -v "$cmd" >/dev/null 2>&1 || { printf 'Required command not found in PATH: %s\n' "$cmd" >&2; exit 2; }
done
oracle_sql_cmd >/dev/null || exit 2

PREFIX="$(sanitize_prefix "${PREFIX:-LGP$(date '+%m%d%H%M%S')}")"
OUTPUT_DIR="${OUTPUT_DIR:-$SCRIPT_DIR/tmp/$PREFIX/performance-fresh}"
INSTANCE="plsql-logger-perf-${PREFIX}"
mkdir -p "$OUTPUT_DIR"


cleanup() {
  [ -z "${PERF_ORACLE_PWD_FILE:-}" ] || rm -f "$PERF_ORACLE_PWD_FILE"
  if [ "$KEEP_CONTAINER" -eq 0 ] && [ "$CONTAINER_CREATED" -eq 1 ]; then
    oracle_container free rm --instance "$INSTANCE" --port "$PORT" >/dev/null 2>&1 || true
  elif [ "$CONTAINER_CREATED" -eq 1 ]; then
    printf 'Performance container kept running: %s (port %s)\n' "$CONTAINER_NAME" "$PORT"
  fi
}
trap cleanup EXIT

printf 'Starting performance database using the official Oracle Free image (instance %s, port %s)...\n' "$INSTANCE" "$PORT"
PERF_PROVIDER_ARGS=(--instance "$INSTANCE" --port "$PORT")
if [ "$REUSE_EXISTING" -ne 1 ]; then
  PERF_PROVIDER_ARGS+=(--replace)
fi
PERF_ORACLE_PWD_FILE="$(mktemp)"
printf '%s' "$ORACLE_PASSWORD" >"$PERF_ORACLE_PWD_FILE"
oracle_container free start "${PERF_PROVIDER_ARGS[@]}" --oracle-password-file "$PERF_ORACLE_PWD_FILE"
CONTAINER_CREATED=1
rm -f "$PERF_ORACLE_PWD_FILE"
oracle_container free wait --instance "$INSTANCE" --port "$PORT"
# metadata prints shell-compatible KEY=value lines (%q-quoted); safe to eval.
eval "$(oracle_container free metadata --instance "$INSTANCE" --port "$PORT")"
CONTAINER_NAME="$ORACLE_CONTAINER_NAME"

ADMIN_CONNECT="sys/$ORACLE_PASSWORD@//$ORACLE_HOST:$ORACLE_PORT/$ORACLE_SERVICE as sysdba"
run_args=(
  --version "$VERSION"
  --prefix "$PREFIX"
  --output-dir "$OUTPUT_DIR/run"
  --users "$PERF_USERS"
  --iterations "$PERF_ITERATIONS"
)
if [ "$KEEP_ENV" -eq 1 ]; then
  run_args+=(--keep-env)
fi
if [ -n "$PERF_BUCKETS" ]; then
  run_args+=(--buckets "$PERF_BUCKETS")
fi
if [ -n "$PERF_WARMUP_ITERATIONS" ]; then
  run_args+=(--warmup-iterations "$PERF_WARMUP_ITERATIONS")
fi

LOGGER_ADMIN_CONNECT="$ADMIN_CONNECT" "$SCRIPT_DIR/run-performance-tests.sh" "${run_args[@]}"

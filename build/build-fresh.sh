#!/usr/bin/env bash
#
# build/build-fresh.sh
#
# Self-contained release build: starts a disposable Oracle Free container
# directly from Oracle's image, creates a build user, and runs build.sh
# with full validation
# against it, and removes the container afterwards. The host needs podman,
# plus the same real sql/sqlplus on PATH that build.sh always required (see
# tests/lib/oracle_cli.sh's preflight check).
#
# The split mirrors the test engine: build.sh stays database-agnostic and
# keeps requiring an existing connection; this wrapper owns the container
# lifecycle -- the same pattern as tests/run-tests-fresh.sh vs run-tests.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$REPO_ROOT/tests/lib/admin_env.sh"
. "$REPO_ROOT/tests/lib/oracle_container.sh"

VERSION="$(<"$REPO_ROOT/VERSION")"
OUTPUT_ZIP=""
OUTPUT_DIR=""
KEEP_CONTAINER=0
REUSE_EXISTING=0

ORACLE_PASSWORD="Logger_Build_1"
PORT=15240
BUILD_USER="LOGGER_BUILD"
BUILD_PWD="Logger_Build_User_1"
# BUILD_FRESH_INSTANCE override: the build-tooling test suite
# (tests/run-build-tests.sh) runs under a separate provider instance so a
# developer's warm build container and its state are never touched.
INSTANCE="${BUILD_FRESH_INSTANCE:-plsql-logger-build}"

usage() {
  cat <<'EOF'
Usage:
  build/build-fresh.sh [options]

Runs the regular release build (build.sh) against a disposable Oracle Free
container started directly from Oracle's image: start container, create
build user, build with full validation cycle, remove container. The host
needs podman, plus the same real sql/sqlplus on PATH that build.sh always required.

Options:
  --version VERSION     Override the repository VERSION.
  --output-zip PATH     Artifact zip destination (default: releases/logger_<version>.zip).
  --output-dir PATH     Keep the expanded artifact folder at PATH.
  --port PORT           Host listener port. Default: 15240.
  --keep-container      Leave the Oracle container running after the build.
  --reuse-existing      Reuse a running container of the same instance (implies --keep-container).
  --help                Show this help text.

Set LOGGER_FREE_IMAGE to select an Oracle Free image tag.
Without --reuse-existing, an existing container of the
same instance is always replaced (fresh database each run); with it, a
running container is reused as-is, which skips the container start time on
repeated builds.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version|-v)
      VERSION="${2:?Missing value for $1}"
      shift 2
      ;;
    --output-zip)
      OUTPUT_ZIP="${2:?Missing value for $1}"
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="${2:?Missing value for $1}"
      shift 2
      ;;
    --port)
      PORT="${2:?Missing value for $1}"
      shift 2
      ;;
    --keep-container)
      KEEP_CONTAINER=1
      shift
      ;;
    --reuse-existing)
      REUSE_EXISTING=1
      KEEP_CONTAINER=1
      shift
      ;;
    --help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown option: %s (see --help)\n' "$1" >&2
      exit 2
      ;;
  esac
done

if [[ ! $VERSION =~ ^[0-9]{2}\.[0-9]+\.[0-9]+$ ]]; then
  printf "Invalid --version '%s'. Expected YY.N.patch.\n" "${VERSION:-}" >&2
  usage >&2
  exit 2
fi
if [[ ! $PORT =~ ^[0-9]+$ ]] || [ "$PORT" -le 0 ]; then
  printf 'Invalid --port value: %s\n' "$PORT" >&2
  exit 2
fi

command -v podman >/dev/null 2>&1 || { printf 'Required command not found in PATH: podman\n' >&2; exit 2; }

if [[ -z ${SQL_CLI:-} ]]; then
  SQL_CLI="$(oracle_sql_cmd)" || exit 2
elif ! "$SQL_CLI" -v 2>&1 | grep -Eq 'SQLcl:|SQL\*Plus:'; then
  echo 'Required Oracle SQL client unavailable via SQL_CLI' >&2
  exit 2
fi
export SQL_CLI

CONTAINER_NAME=""
CONTAINER_CREATED=0

cleanup() {
  [ -z "${ORACLE_PWD_FILE:-}" ] || rm -f "$ORACLE_PWD_FILE"
  if [ "$KEEP_CONTAINER" -eq 1 ]; then
    if [ -n "$CONTAINER_NAME" ]; then
      printf 'Build container kept running: %s (port %s)\n' "$CONTAINER_NAME" "$PORT"
    fi
  elif [ "$CONTAINER_CREATED" -eq 1 ]; then
    oracle_container free rm --instance "$INSTANCE" --port "$PORT" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

PROVIDER_ARGS=(--instance "$INSTANCE" --port "$PORT")
if [ "$REUSE_EXISTING" -ne 1 ]; then
  # Without reuse, always start from a known-clean database: replace
  # whatever is there (stopped, orphaned, or from an older run) instead of
  # failing on it.
  PROVIDER_ARGS+=(--replace)
fi

ORACLE_PWD_FILE="$(mktemp)"
printf '%s' "$ORACLE_PASSWORD" >"$ORACLE_PWD_FILE"

printf 'Starting build database using the official Oracle Free image (instance %s, port %s)...\n' "$INSTANCE" "$PORT"
oracle_container free start "${PROVIDER_ARGS[@]}" --oracle-password-file "$ORACLE_PWD_FILE"
CONTAINER_CREATED=1
rm -f "$ORACLE_PWD_FILE"

oracle_container free wait --instance "$INSTANCE" --port "$PORT"

# metadata prints shell-compatible KEY=value lines (%q-quoted); safe to eval.
METADATA="$(oracle_container free metadata --instance "$INSTANCE" --port "$PORT")"
eval "$METADATA"
CONTAINER_NAME="$ORACLE_CONTAINER_NAME"

ADMIN_CONNECT="sys/$ORACLE_PASSWORD@//$ORACLE_HOST:$ORACLE_PORT/$ORACLE_SERVICE as sysdba"

printf 'Creating build user %s...\n' "$BUILD_USER"
run_sql_script "$ADMIN_CONNECT" "$REPO_ROOT/tests/lib/drop_user.sql" "$BUILD_USER"
run_sql_script "$ADMIN_CONNECT" "$REPO_ROOT/source/install/create_user.sql" \
  "$BUILD_USER" USERS TEMP "$BUILD_PWD"

BUILD_CONN="$(build_user_connect "$BUILD_USER" "$BUILD_PWD" "//$ORACLE_HOST:$ORACLE_PORT/$ORACLE_SERVICE")"

build_args=(-v "$VERSION")
[ -z "$OUTPUT_ZIP" ] || build_args+=(--output-zip "$OUTPUT_ZIP")
[ -z "$OUTPUT_DIR" ] || build_args+=(--output-dir "$OUTPUT_DIR")

LOGGER_CONNECT="$BUILD_CONN" "$SCRIPT_DIR/build.sh" "${build_args[@]}"

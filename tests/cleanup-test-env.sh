#!/usr/bin/env bash
#
# Drop the prefixed temporary users and tablespaces created by
# tests/provision-test-env.sh.
#
# Never infer ownership from a prefix alone.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ADMIN_CONNECT=""
PREFIX=""
OUTPUT_DIR=""

usage() {
  cat <<'EOF'
Usage:
  tests/cleanup-test-env.sh --admin-connect "<admin-connection>" --prefix PREFIX

Options:
  --output-dir DIR         Directory containing the manifest from provisioning.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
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

ADMIN_CONNECT="${ADMIN_CONNECT:-${LOGGER_ADMIN_CONNECT:-}}"
if [[ -z "$ADMIN_CONNECT" || -z "$PREFIX" ]]; then
  usage >&2
  exit 2
fi

. "$SCRIPT_DIR/lib/admin_env.sh"

PREFIX="$(sanitize_prefix "$PREFIX")"
OUTPUT_DIR="${OUTPUT_DIR:-$SCRIPT_DIR/tmp/$PREFIX}"
MANIFEST_FILE="$OUTPUT_DIR/test-env.manifest"
if [[ ! -f $MANIFEST_FILE || -L $MANIFEST_FILE ]]; then
  echo "No regular environment manifest at $MANIFEST_FILE. Refusing cleanup." >&2
  exit 1
fi
requested_prefix=$PREFIX
BOOTSTRAP_ADMIN_CONNECT=$ADMIN_CONNECT
# Written by provision-test-env.sh with mode 0600 and shell quoting. Do not edit.
# shellcheck disable=SC1090
. "$MANIFEST_FILE"
ADMIN_CONNECT=$BOOTSTRAP_ADMIN_CONNECT
[[ $PREFIX == "$requested_prefix" ]] || { echo "Manifest prefix mismatch" >&2; exit 1; }

oracle_sql_cmd >/dev/null || exit 2

if [[ ${BUILD_ONLY:-} != 0 && ${BUILD_ONLY:-} != 1 ]]; then
  echo "Missing or invalid provisioning scope. Refusing cleanup." >&2
  exit 1
fi
if [[ $BUILD_ONLY == 1 ]]; then
  [[ $TABLESPACE_MODE == SHARED && $BUILD_USER == "${PREFIX}_PBUILD" ]]
  [[ -z $ADMIN_USER || $ADMIN_USER == "${PREFIX}_PADMIN" ]]
  for user in "${PERF_CREATED[@]}"; do
    [[ $user =~ ^${PREFIX}_PCUR(_U[0-9]+)?$ ]] || exit 1
  done
  for ((i=${#PERF_CREATED[@]}-1; i>=0; i--)); do
    run_sql_script "$ADMIN_CONNECT" "$SCRIPT_DIR/lib/drop_user.sql" "${PERF_CREATED[i]}"
  done
  run_sql_script "$ADMIN_CONNECT" "$SCRIPT_DIR/lib/drop_user.sql" "$BUILD_USER"
  if [[ -n $ADMIN_USER ]]; then
    run_sql_script "$ADMIN_CONNECT" "$SCRIPT_DIR/lib/drop_user.sql" "$ADMIN_USER"
  fi
else
  # Retain cleanup support for manifests from older runners.
  legacy_nc=-
  if [[ ! -v B_DEMO_USER ]]; then
    legacy_nc=$NC_USER
    B_DEMO_USER=$NC_DEMO_USER
    B_DEMO_OLD_USER=$NC_DEMO_OLD_USER
  fi
  run_sql_script "$ADMIN_CONNECT" "$REPO_ROOT/tests/sql/admin/cleanup_test_env.sql" \
    "$DATA_TABLESPACE" "$TEMP_TABLESPACE" "$TABLESPACE_MODE" \
    "${ADMIN_USER:--}" "$BUILD_USER" "$A_USER" "$B_USER" "$legacy_nc" \
    "$A_DEMO_USER" "$A_DEMO_OLD_USER" \
    "$B_DEMO_USER" "${B_DEMO_OLD_USER:--}"
fi

if [ -f "$MANIFEST_FILE" ]; then
  rm -f "$MANIFEST_FILE"
  printf 'Removed credential manifest %s\n' "$MANIFEST_FILE"
fi

#!/usr/bin/env bash
#
# tests/provision-test-env.sh
#
# Provision a temporary, prefix-scoped Logger test environment on an existing
# Oracle database.
#
# Design intent:
# - Reuse an existing database instead of forcing a fresh container for every run.
# - Keep SYSDBA usage to the smallest possible bootstrap window.
# - If the supplied admin connection is SYSDBA, create a temporary
#   <PREFIX>_ADMIN user with only the privileges the test harness actually
#   needs, then switch to that user for all further work.
# - Create isolated prefixed tablespaces and users so repeated runs can coexist
#   and be cleaned up deterministically.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_DIR=""
ADMIN_CONNECT=""
PREFIX=""
BUILD_ONLY=0

usage() {
  cat <<'EOF'
Usage:
  tests/provision-test-env.sh --admin-connect "<admin-connection>" [options]

Options:
  --admin-connect STRING   SYSDBA or admin connection with sufficient privileges.
  --prefix PREFIX          Prefix for temporary users and tablespaces.
  --output-dir DIR         Output directory for logs and the generated manifest.
  --build-only             Provision only the build user; skip scenario users.
  --help                   Show this help text.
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
    --build-only)
      BUILD_ONLY=1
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

. "$SCRIPT_DIR/lib/admin_env.sh"

ADMIN_CONNECT="${ADMIN_CONNECT:-${LOGGER_ADMIN_CONNECT:-}}"
if [[ -z "$ADMIN_CONNECT" ]]; then
  printf -- '--admin-connect or LOGGER_ADMIN_CONNECT is required\n' >&2
  exit 2
fi

SQL_CLI="$(oracle_sql_cmd)" || exit 2

PREFIX="$(sanitize_prefix "${PREFIX:-LG$(date '+%m%d%H%M%S')}")"
OUTPUT_DIR="${OUTPUT_DIR:-$SCRIPT_DIR/tmp/$PREFIX}"
LOG_DIR="$OUTPUT_DIR/logs"
mkdir -p "$LOG_DIR"

LOCATOR="$(derive_locator "$ADMIN_CONNECT")"
ADMIN_USER="$(compose_test_name "$PREFIX" "ADMIN")"
# This account can grant any privilege. Its password must not follow from its name.
ADMIN_PWD="Lg$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')_a1"
EFFECTIVE_ADMIN_CONNECT="$ADMIN_CONNECT"
# Used by write_test_env_manifest in admin_env.sh.
# shellcheck disable=SC2034
APEX_PRESENT="$(detect_apex_presence "$EFFECTIVE_ADMIN_CONNECT")"
if [[ $BUILD_ONLY == 0 && $(detect_omf_support "$EFFECTIVE_ADMIN_CONNECT") == TRUE ]]; then
  TABLESPACE_MODE="PREFIXED"
  DATA_TABLESPACE="$(compose_test_name "$PREFIX" "DATA")"
  TEMP_TABLESPACE="$(compose_test_name "$PREFIX" "TEMP")"
else
  TABLESPACE_MODE="SHARED"
  DATA_TABLESPACE="$(get_database_property "$EFFECTIVE_ADMIN_CONNECT" DEFAULT_PERMANENT_TABLESPACE)"
  TEMP_TABLESPACE="$(get_database_property "$EFFECTIVE_ADMIN_CONNECT" DEFAULT_TEMP_TABLESPACE)"
fi

BUILD_USER="$(compose_test_name "$PREFIX" "BUILD")"
BUILD_PWD="$(compose_test_password "$PREFIX" "BUILD")"
if [[ $BUILD_ONLY == 1 ]]; then
  ADMIN_USER="${PREFIX}_PADMIN"
  BUILD_USER="${PREFIX}_PBUILD"
else
  A_USER="$(compose_context_owner_name "$PREFIX" "A")"
  A_PWD="$(compose_test_password "$PREFIX" "A")"
  B_USER="$(compose_context_owner_name "$PREFIX" "B")"
  B_PWD="$(compose_test_password "$PREFIX" "B")"
  # Demo credentials are consumed by write_test_env_manifest in admin_env.sh.
  # shellcheck disable=SC2034
  {
    A_DEMO_USER="$(compose_test_name "$PREFIX" "DEMO_A")"
    A_DEMO_PWD="$(compose_test_password "$PREFIX" "DEMO_A")"
    A_DEMO_OLD_USER="$(compose_test_name "$PREFIX" "DMOOLD_A")"
    A_DEMO_OLD_PWD="$(compose_test_password "$PREFIX" "DMOOLD_A")"
    B_DEMO_USER="$(compose_test_name "$PREFIX" "DEMO_B")"
    B_DEMO_PWD="$(compose_test_password "$PREFIX" "DEMO_B")"
  }
fi

MANIFEST_FILE="$OUTPUT_DIR/test-env.manifest"
BOOTSTRAP_CREATE_USER="$REPO_ROOT/source/install/create_user.sql"

printf 'Provisioning Logger test environment with prefix %s\n' "$PREFIX"
check_connect "$ADMIN_CONNECT" "$LOG_DIR/00_connect.log"

if [[ -e $MANIFEST_FILE || -L $MANIFEST_FILE ]]; then
  echo "Existing manifest: $MANIFEST_FILE. Clean up first or use another directory." >&2
  exit 1
fi

# Never infer ownership from a prefix. Refuse existing accounts and tablespaces
# before the first DDL. CREATE also fails on races.
if [[ $BUILD_ONLY == 1 ]]; then
  owned_users=("$ADMIN_USER" "$BUILD_USER" "${PREFIX}_PCUR")
else
  owned_users=("$ADMIN_USER" "$BUILD_USER" "$A_USER" "$B_USER" "$A_DEMO_USER"
               "$A_DEMO_OLD_USER" "$B_DEMO_USER")
fi
printf -v user_list ",'%s'" "${owned_users[@]}"
collisions=$(run_scalar_query "$ADMIN_CONNECT" "select count(*) from dba_users
  where username in (${user_list:1})
     or regexp_like(username, '^${PREFIX}_PCUR_U[0-9]+$');")
if [[ $collisions == 0 && $TABLESPACE_MODE == PREFIXED ]]; then
  collisions=$(run_scalar_query "$ADMIN_CONNECT" "select count(*) from dba_tablespaces
    where tablespace_name in ('$DATA_TABLESPACE','$TEMP_TABLESPACE');")
fi
if [[ $collisions != 0 ]]; then
  echo "Users or tablespaces with prefix $PREFIX already exist. Choose another prefix, or remove a" \
    "previous environment with cleanup-test-env.sh and its manifest." >&2
  exit 1
fi

# On failure remove only what this run created. A concurrent run with the same
# prefix can pass the check above, but its objects are not ours to drop.
created_users=()
drop_partial_environment() {
  local rc=$? i mode=SHARED log="$LOG_DIR/99_cleanup_partial.log"
  local -a names=()
  trap - EXIT
  echo 'Provisioning failed. Removing the partial environment.' >&2
  if grep -Eq '^Created (temporary )?tablespace ' "$LOG_DIR/04_create_tablespaces.log" 2>/dev/null; then
    mode=$TABLESPACE_MODE
  fi
  for ((i=0; i<9; i++)); do names+=("${created_users[i]:--}"); done
  run_sql_script "$ADMIN_CONNECT" "$REPO_ROOT/tests/sql/admin/cleanup_test_env.sql" \
    "$DATA_TABLESPACE" "$TEMP_TABLESPACE" "$mode" "${names[@]}" >"$log" ||
    echo "Cleanup failed. See $log" >&2
  exit "$rc"
}

track_user() { created_users+=("$1"); }
rm -f -- "$LOG_DIR/04_create_tablespaces.log"
trap drop_partial_environment EXIT

if [ "$(get_isdba "$ADMIN_CONNECT")" = "TRUE" ]; then
  # Bootstrap a dedicated prefixed admin so the actual provisioning path does
  # not keep running as SYS. This makes the required privilege set explicit and
  # reusable against long-lived shared databases.
  create_user_tracked "$ADMIN_USER" "$LOG_DIR/01_create_prefix_admin.log" \
    run_sql_script "$ADMIN_CONNECT" "$REPO_ROOT/tests/sql/admin/create_test_admin.sql" \
    "$ADMIN_USER" "$ADMIN_PWD"
  EFFECTIVE_ADMIN_CONNECT="$(build_user_connect "$ADMIN_USER" "$ADMIN_PWD" "$LOCATOR")"
else
  ADMIN_USER=""
  ADMIN_PWD=""
fi
run_admin_preflight "$EFFECTIVE_ADMIN_CONNECT" "$LOG_DIR/02_admin_preflight.log"

if [[ "$TABLESPACE_MODE" = "PREFIXED" ]]; then
  run_sql_script "$EFFECTIVE_ADMIN_CONNECT" "$REPO_ROOT/tests/sql/admin/create_test_tablespaces.sql" \
    "$DATA_TABLESPACE" "$TEMP_TABLESPACE" \
    >"$LOG_DIR/04_create_tablespaces.log"
else
  printf 'Reusing existing tablespaces %s / %s\n' "$DATA_TABLESPACE" "$TEMP_TABLESPACE" >"$LOG_DIR/04_create_tablespaces.log"
fi

create_owner_user() {
  local user="$1" password="$2" logfile="$3"
  create_user_tracked "$user" "$logfile" \
    run_sql_script "$EFFECTIVE_ADMIN_CONNECT" "$BOOTSTRAP_CREATE_USER" \
    "$user" "$DATA_TABLESPACE" "$TEMP_TABLESPACE" "$password"
}

create_owner_user "$BUILD_USER" "$BUILD_PWD" "$LOG_DIR/05_create_build_user.log"
if [ "$BUILD_ONLY" -eq 0 ]; then
  create_owner_user "$A_USER" "$A_PWD" "$LOG_DIR/06_create_owner_a.log"
  create_owner_user "$B_USER" "$B_PWD" "$LOG_DIR/07_create_owner_b.log"
  # Exercise the base installation privileges on the fresh owner.
  sql_client "$EFFECTIVE_ADMIN_CONNECT" <<SQLEOF >"$LOG_DIR/08_restrict_owner_b.log"
WHENEVER SQLERROR EXIT FAILURE
REVOKE CREATE JOB FROM $B_USER;
EXIT
SQLEOF
fi

# Keep the login of the created administrator only, never the supplied one.
[[ -n $ADMIN_USER ]] || EFFECTIVE_ADMIN_CONNECT=""
write_test_env_manifest "$MANIFEST_FILE"
trap - EXIT
printf 'Manifest written to %s\n' "$MANIFEST_FILE"

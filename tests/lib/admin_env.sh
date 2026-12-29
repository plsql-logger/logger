. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/oracle_cli.sh"

sanitize_prefix() {
  local value="${1:-}"
  value="${value^^}"
  value="${value//[^A-Z0-9_]/_}"
  value="${value#_}"
  value="${value%_}"
  value="${value:0:18}"
  if [ -z "$value" ]; then
    value="LOGTEST"
  fi
  printf '%s' "$value"
}

strip_sys_role_suffix() {
  local value="$1"
  shopt -s nocasematch
  if [[ "$value" =~ ^(.*)[[:space:]]+as[[:space:]]+sys(dba|oper)$ ]]; then
    value="${BASH_REMATCH[1]}"
  fi
  shopt -u nocasematch
  printf '%s' "$value"
}

derive_locator() {
  local value
  value="$(strip_sys_role_suffix "$1")"
  if [[ "$value" == *@* ]]; then
    # A quoted password can contain an @ as well.
    printf '%s' "${value##*@}"
  else
    printf '%s' ""
  fi
}

build_user_connect() {
  local user="$1" password="$2" locator="$3"
  if [ -n "$locator" ]; then
    printf '%s/%s@%s' "$user" "$password" "$locator"
  else
    printf '%s/%s' "$user" "$password"
  fi
}

run_sql_script() {
  local connect="$1" script="$2"
  shift 2
  local invocation arg
  invocation="@\"$script\""
  for arg in "$@"; do
    # Test-generated arguments are passed as quoted SQLcl script parameters.
    invocation+=" \"${arg//\"/\"\"}\""
  done

  # WHENEVER OSERROR ends both clients if the script is missing. These scripts
  # include no others, so the SP2-0310 check of sql_exec is not needed here.
  # Included SQL files stay composable; this invocation owns the client exit.
  sql_client "$connect" <<EOF
set verify off
whenever oserror exit failure
whenever sqlerror exit failure
$invocation
exit
EOF
}

# Usage: create_user_tracked USER LOGFILE COMMAND...
# Calls track_user of the sourcing script for every account this run created.
create_user_tracked() {
  local user="$1" logfile="$2" rc=0
  shift 2
  "$@" >"$logfile" 2>&1 || rc=$?
  # A failed grant still leaves our user behind. ORA-01920 means it is not ours.
  if [[ $rc == 0 ]] || ! grep -q 'ORA-01920' "$logfile"; then track_user "$user"; fi
  if [[ $rc != 0 ]]; then cat "$logfile" >&2; fi
  return "$rc"
}

compose_test_name() {
  local prefix tag
  prefix="$(sanitize_prefix "$1")"
  tag="${2^^}"
  printf '%s_%s' "$prefix" "$tag"
}

compose_context_owner_name() {
  local prefix discriminator base
  prefix="$(sanitize_prefix "$1")"
  discriminator="${2^^}"
  # Keep long owner names stable across runs. Only the 3.1.1 fixture in A
  # uses the shared first 23 bytes to derive a context namespace.
  base="${prefix}_CTX_OWNER"
  while [[ ${#base} -lt 24 ]]; do
    base+="X"
  done
  base="${base:0:24}"
  printf '%s_%s' "$base" "$discriminator"
}

compose_test_password() {
  local prefix tag core
  prefix="$(sanitize_prefix "$1")"
  tag="${2^^}"
  core="${prefix}${tag}"
  core="${core//_/}"
  # ADB requires at least 12 characters, including the five fixed ones.
  if (( ${#core} < 7 )); then core="${core}Test8Ax"; fi
  core="${core:0:20}"
  printf 'Lg%s_a1' "$core"
}

run_admin_preflight() {
  local admin_connect="$1"
  local logfile="$2"
  run_sql_script "$admin_connect" "$REPO_ROOT/tests/sql/admin/check_test_admin_privs.sql" >"$logfile"
}

check_connect() {
  local connect="$1"
  local logfile="$2"
  sql_client "$connect" <<'EOF' >"$logfile"
whenever sqlerror exit failure
select 'CONNECT_OK' from dual;
exit
EOF
}

# Requires pipefail, which every caller sets. Otherwise tr hides a client error.
run_scalar_query() {
  local connect="$1" sql="$2"
  sql_client "$connect" <<EOF | tr -d '[:space:]'
set heading off
set feedback off
set pagesize 0
whenever sqlerror exit failure
$sql
exit
EOF
}

get_isdba() {
  local connect="$1"
  run_scalar_query "$connect" "select sys_context('USERENV', 'ISDBA') from dual;"
}

detect_apex_presence() {
  local connect="$1"
  run_scalar_query "$connect" "select case
         when exists (
           select 1
             from dba_registry
            where comp_id = 'APEX'
              and status = 'VALID'
         )
         then 'TRUE'
         else 'FALSE'
       end
  from dual;"
}

detect_omf_support() {
  local connect="$1"
  run_scalar_query "$connect" "select case
         when exists (
           select 1
             from v\$parameter
            where name = 'db_create_file_dest'
              and value is not null
         )
         then 'TRUE'
         else 'FALSE'
       end
  from dual;"
}

get_database_property() {
  local connect="$1" property_name="$2"
  run_scalar_query "$connect" "select property_value
  from database_properties
 where property_name = upper('$property_name');"
}

write_test_env_manifest() {
  local outfile="$1"
  local tmpfile

  tmpfile="$(umask 077; mktemp "${outfile}.tmp.XXXXXX")"
  {
    printf 'PREFIX=%q\n' "$PREFIX"
    printf 'EFFECTIVE_ADMIN_CONNECT=%q\n' "$EFFECTIVE_ADMIN_CONNECT"
    printf 'ADMIN_USER=%q\n' "$ADMIN_USER"
    printf 'LOCATOR=%q\n' "$LOCATOR"
    printf 'APEX_PRESENT=%q\n' "$APEX_PRESENT"
    printf 'TABLESPACE_MODE=%q\n' "$TABLESPACE_MODE"
    printf 'DATA_TABLESPACE=%q\n' "$DATA_TABLESPACE"
    printf 'TEMP_TABLESPACE=%q\n' "$TEMP_TABLESPACE"
    printf 'BUILD_USER=%q\n' "$BUILD_USER"
    printf 'BUILD_PWD=%q\n' "$BUILD_PWD"
    printf 'BUILD_ONLY=%q\n' "${BUILD_ONLY:-0}"
    if [[ ${BUILD_ONLY:-0} == 1 ]]; then
      printf 'PERF_CREATED=()\n'
    else
      printf 'A_USER=%q\n' "$A_USER"
      printf 'A_PWD=%q\n' "$A_PWD"
      printf 'B_USER=%q\n' "$B_USER"
      printf 'B_PWD=%q\n' "$B_PWD"
      printf 'A_DEMO_USER=%q\n' "$A_DEMO_USER"
      printf 'A_DEMO_PWD=%q\n' "$A_DEMO_PWD"
      printf 'A_DEMO_OLD_USER=%q\n' "$A_DEMO_OLD_USER"
      printf 'A_DEMO_OLD_PWD=%q\n' "$A_DEMO_OLD_PWD"
      printf 'B_DEMO_USER=%q\n' "$B_DEMO_USER"
      printf 'B_DEMO_PWD=%q\n' "$B_DEMO_PWD"
    fi
  } >"$tmpfile"
  chmod 600 "$tmpfile"
  mv -f "$tmpfile" "$outfile"
}

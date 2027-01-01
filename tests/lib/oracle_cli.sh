oracle_sql_cmd() {
  # Honor an explicit choice like build.sh does. Never fall back silently to
  # the other client, or the run proves something else than requested.
  if [[ -n ${SQL_CLI:-} ]]; then
    if "$SQL_CLI" -v 2>&1 | grep -Eq 'SQLcl:|SQL\*Plus:'; then
      printf '%s' "$SQL_CLI"
      return 0
    fi
    printf "SQL_CLI='%s' is not a working SQLcl or SQL*Plus\n" "$SQL_CLI" >&2
    return 1
  fi
  # Several distros ship an unrelated 'sql' executable (e.g. Fedora's
  # parallel package). Verify the product banner before accepting the
  # ambiguous command name, instead of letting a wrong binary fail silently
  # downstream (it will not error, it will just never connect).
  if command -v sql >/dev/null 2>&1; then
    if sql -v 2>&1 | grep -q 'SQLcl:'; then
      printf 'sql'
      return 0
    fi
    printf "warning: '%s' does not look like Oracle SQLcl, ignoring\n" "$(command -v sql)" >&2
  fi
  if command -v sqlplus >/dev/null 2>&1; then
    if sqlplus -v 2>&1 | grep -q 'SQL\*Plus:'; then
      printf 'sqlplus'
      return 0
    fi
    printf "warning: '%s' does not look like Oracle SQL*Plus, ignoring\n" "$(command -v sqlplus)" >&2
  fi
  echo 'Required Oracle SQL client not found in PATH: sql or sqlplus' >&2
  return 1
}

# Command lines are visible to every local user. Send the login on stdin.
# WHENEVER SQLERROR also ends the client after a failed CONNECT. It never
# prompts, so SQL*Plus needs no -L here. Checked with 19.33 and 23.26.4.
# The defaults are restored, so each caller keeps its own error policy.
sql_login() {
  printf 'whenever sqlerror exit failure\nwhenever oserror exit failure\nset define off\nconnect %s\nset define on\nwhenever sqlerror continue\nwhenever oserror continue\n' "$1"
}

# Usage: sql_client CONNECT <<SQL. Returns the status of the client itself.
sql_client() {
  local cli="${SQL_CLI:-}"
  if [[ -z $cli ]]; then cli="$(oracle_sql_cmd)" || return 1; fi
  # SQL*Plus skips a CONNECT without a password and still exits successfully.
  if [[ $1 == *$'\n'* || $1 != *\"* && ! $1 =~ ^[^/@]*/ ]]; then
    echo 'Invalid connection. Use user/password@service or /@wallet_alias.' >&2
    return 1
  fi
  "$cli" -s /nolog < <(sql_login "$1"; cat)
}

# Record the selected client, even when "sqlplus" is a symlink to SQLcl.
# Only copy recognized fields. Banners and login errors may contain secrets.
log_test_versions() {
  local banner client=unknown release=unknown full=unknown compatible=unknown apex=unknown
  local output line
  banner=$("$SQL_CLI" -v 2>&1) || banner=''
  if [[ $banner == *'SQLcl:'* ]]; then
    client=SQLcl
  elif [[ $banner == *'SQL*Plus:'* ]]; then
    client='SQL*Plus'
  fi
  if [[ $banner =~ Version[[:space:]]+([0-9.]+) || $banner =~ Release[[:space:]]+([0-9.]+) ]]; then
    release=${BASH_REMATCH[1]}
  fi
  if [[ $client != unknown ]]; then client+=" $release"; fi
  printf 'SQL client: %s\n' "$client"

  # Individual views may be unavailable to a restricted schema. Keep the
  # other observations and let the actual tests handle connection failures.
  output=$(sql_client "$1" 2>/dev/null <<'EOF'
set heading off feedback off pagesize 0 linesize 200 serveroutput on
select 'ENV VERSION_FULL=' || version_full from product_component_version
 where product like 'Oracle%Database%';
declare
  v varchar2(100);
  c varchar2(100);
begin
  dbms_utility.db_version(v,c);
  dbms_output.put_line('ENV COMPATIBLE=' || c);
end;
/
select 'ENV APEX=' || version_no from apex_release;
exit
EOF
  ) || output=''
  while read -r line; do
    if [[ $line =~ ^ENV[[:space:]](VERSION_FULL|COMPATIBLE|APEX)=([0-9]+(\.[0-9]+)+)$ ]]; then
      case ${BASH_REMATCH[1]} in
        VERSION_FULL) full=${BASH_REMATCH[2]} ;;
        COMPATIBLE) compatible=${BASH_REMATCH[2]} ;;
        APEX) apex=${BASH_REMATCH[2]} ;;
      esac
    fi
  done <<<"$output"
  if [[ $apex == unknown && ${APEX_PRESENT:-} == FALSE ]]; then apex='not detected'; fi
  printf 'Database: VERSION_FULL=%s COMPATIBLE=%s APEX=%s\n' "$full" "$compatible" "$apex"
}

# A prebuilt release skips the build but still needs this guard.
require_empty_schema() {
  sql_client "$1" <<'EOF'
whenever oserror exit failure
whenever sqlerror exit failure
declare
  n number;
begin
  select count(*) into n from user_objects where rownum = 1;
  if n > 0 or sys_context('USERENV','CURRENT_SCHEMA') <> user
     or sys_context('USERENV','ISDBA') = 'TRUE' then
    raise_application_error(-20000, 'Build requires an empty, dedicated schema');
  end if;
end;
/
exit
EOF
}

# Standard Edition 2 has no partitioning. Any other answer keeps the checks.
has_partitioning() {
  ! sql_client "$1" <<'EOF' | tr -d ' \t' | grep -qx FALSE
set heading off
set feedback off
select value from v$option where parameter = 'Partitioning';
exit
EOF
}

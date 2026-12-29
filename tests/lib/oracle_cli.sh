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

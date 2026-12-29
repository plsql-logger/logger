#!/usr/bin/env bash
# Three empty disposable schemas on the same database. No DDL as an admin.
set -euo pipefail
: "${REGULAR_CONNECT:?Set REGULAR_CONNECT}" "${NOOP_CONNECT:?Set NOOP_CONNECT}" "${CALLER_CONNECT:?Set CALLER_CONNECT}"
. "$(dirname "$0")/lib/oracle_cli.sh"
cd "${1:?Pass the unpacked Logger build directory}"
for file in logger_install.sql logger_no_op.sql uninstall_logger.sql scripts/{grant_logger_to_user,create_logger_synonyms}.sql; do
  test -s "$file"
done

run() {
  sql_client "$1" <<SQL
whenever sqlerror exit failure rollback
whenever oserror exit failure rollback
set heading off feedback off verify off pagesize 0 linesize 256
$2
exit
SQL
}

owner() {
  local name
  require_empty_schema "$1" >&2 || return 1
  # Trim client padding only. Never turn a quoted "A B" into owner AB.
  name=$(run "$1" "select ':' || user || ':' from dual;") || return 1
  if [[ $name =~ ^[[:space:]]*:([A-Z][A-Z0-9_]*):[[:space:]]*$ ]]; then
    echo "${BASH_REMATCH[1]}"
  else
    echo 'Expected a simple uppercase schema name' >&2
    return 1
  fi
}
regular=$(owner "$REGULAR_CONNECT")
noop=$(owner "$NOOP_CONNECT")
caller=$(owner "$CALLER_CONNECT")
[[ $regular != "$noop" && $regular != "$caller" && $caller != "$noop" ]] || {
  echo 'Use three distinct schemas' >&2
  exit 1
}

run "$REGULAR_CONNECT" "@logger_install.sql
@scripts/grant_logger_to_user.sql $caller"
run "$CALLER_CONNECT" "@scripts/create_logger_synonyms.sql $regular
create procedure caller_probe is begin logger.log('move probe'); end;
/
exec caller_probe"
run "$REGULAR_CONNECT" "declare n number; begin
  select count(*) into n from logger_logs where text='move probe';
  if n <> 1 then raise_application_error(-20100,'Expected one regular log'); end if;
end;
/"
run "$NOOP_CONNECT" "@logger_no_op.sql
@scripts/grant_logger_to_user.sql $caller"
run "$CALLER_CONNECT" "create or replace synonym logger for $noop.logger;
exec caller_probe"
run "$REGULAR_CONNECT" "@uninstall_logger.sql
declare n number; begin
  select count(*) into n from user_objects;
  if n <> 0 then raise_application_error(-20100,'Regular objects remain'); end if;
end;
/"
run "$CALLER_CONNECT" "exec caller_probe
declare n number; begin
  select count(*) into n from user_objects where object_name='CALLER_PROBE'
    and object_type='PROCEDURE' and status='VALID';
  if n <> 1 then raise_application_error(-20100,'Caller is invalid'); end if;
end;
/"
run "$NOOP_CONNECT" "declare n number; begin
  select count(*) into n from logger_logs;
  if n <> 0 then raise_application_error(-20100,'No-op wrote logs'); end if;
end;
/"
echo 'Caller moved to no-op successfully'

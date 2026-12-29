#!/usr/bin/env bash
# Explicit DBA opt-in. Use only a disposable PDB. No real owner is needed.
set -euo pipefail
: "${CONTEXT_ADMIN_CONNECT:?Supply a disposable test PDB administrator}"
. "$(cd "$(dirname "$0")" && pwd)/lib/oracle_cli.sh"
cd "${1:?Pass the unpacked Logger build directory}"
test -s scripts/cleanup_logger_contexts.sql
log=$(mktemp)
trap 'rm -f "$log"' EXIT
owner="LG$(od -An -N13 -tx1 /dev/urandom | tr -d ' \n' | tr a-f A-F)"
legacy="${owner:0:23}_LOGCTX"
recent="${owner}_LOGCTX"
echo "Testing $legacy and $recent"

# Never replace a pre-existing context. A conflict on the second candidate
# must also preserve the first, which has a valid binding.
if sql_client "$CONTEXT_ADMIN_CONNECT" >"$log" 2>&1 <<SQL
whenever oserror exit failure
whenever sqlerror exit failure
create context $legacy using $owner.logger accessed globally;
create context $recent using $owner.other_package accessed globally;
@scripts/cleanup_logger_contexts.sql APPLY:$owner
exit success
SQL
then
  cat "$log"
  exit 1
fi
grep -q 'ORA-20051' "$log" || { cat "$log"; exit 1; }

sql_client "$CONTEXT_ADMIN_CONNECT" <<SQL
whenever oserror exit failure
whenever sqlerror exit failure
declare
  n number;
begin
  select count(*) into n from dba_context where schema = '$owner'
    and ((namespace = '$legacy' and package = 'LOGGER')
      or (namespace = '$recent' and package = 'OTHER_PACKAGE'));
  if n <> 2 then raise_application_error(-20194, 'Conflict changed a binding'); end if;
end;
/
drop context $recent;
create context $recent using $owner.logger accessed globally;
@scripts/cleanup_logger_contexts.sql $owner
declare
  n number;
begin
  select count(*) into n from dba_context where namespace in ('$legacy','$recent');
  if n <> 2 then raise_application_error(-20195, 'Preview changed a binding'); end if;
end;
/
@scripts/cleanup_logger_contexts.sql APPLY:$owner
@scripts/cleanup_logger_contexts.sql APPLY:$owner
declare
  n number;
begin
  select count(*) into n from dba_context where namespace in ('$legacy','$recent');
  if n <> 0 then raise_application_error(-20196, 'Cleanup left a binding'); end if;
end;
/
prompt Legacy context cleanup checks passed
exit success
SQL

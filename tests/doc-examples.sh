#!/usr/bin/env bash
# Emit reviewed examples for one role. Never connect or execute owner DDL here.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
usage() { echo "Usage: $0 writer|reader|plugin|owner [--output FILE]" >&2; exit 2; }
case ${1:-} in
  writer) role=Writer ;;
  reader) role=Reader ;;
  plugin) role='Plugin owner' ;;
  owner) role=Owner ;;
  *) usage ;;
esac
# Redirecting stdout truncates an existing file before we start. With
# --output, stage beside the target so a successful rename is atomic.
if (( $# == 1 )); then
  tmp=$(mktemp)
elif (( $# == 3 )) && [[ $2 == --output && -n $3 ]]; then
  tmp=$(mktemp -- "$3.tmp.XXXXXXXX")
else
  usage
fi
trap 'rm -f -- "$tmp"' EXIT
(
cd "$repo"
cat <<'SQL'
whenever sqlerror exit failure rollback
whenever oserror exit failure rollback
set serveroutput on size unlimited
set sqlblanklines on
set define off
SQL
if [[ $role == Writer ]]; then
  cat <<'SQL'
declare
  l_count number;
begin
  execute immediate 'select count(*) from logger_logs where 1=0' into l_count;
  raise_application_error(-20190, 'Use an execute-only writer');
exception when others then
  if sqlcode not in (-942, -1031) then raise; end if;
end;
/
SQL
fi
awk -v role="$role" '
  FNR == 1 && (active || pending) { exit 1 }
  $0 == "**" role "**" && !active && !pending { pending=1; next }
  pending && NF {
    if ($0 != "```sql") exit 1
    print "prompt " FILENAME ":" FNR
    pending=0; active=1; body=0; count++
    next
  }
  active && $0 == "```" { if (!body) exit 1; active=0; next }
  active && /^```/ { exit 1 }
  active && NF { body=1 }
  active { print }
  END { if (!count || active || pending) exit 1 }
' docs/logger-api.md docs/best-practices.md docs/plugins.md
case $role in
  Writer) cat <<'SQL'
-- Verify propagation in the writer. Check persisted scopes separately as reader.
declare
  procedure check_error(p_code number) is
  begin
    if logger.last_log_id is null or nvl(logger.last_log_status, '?') <> 'STORED' then
      raise_application_error(-20191, 'Expected stored error ' || p_code);
    end if;
  end;
begin
  logger.reset_session;
  begin
    p_demo_procedure(null, 'Lee');
    raise_application_error(-20192, 'Employee error swallowed');
  exception when others then
    if sqlcode <> -20001 then raise; end if;
    check_error(sqlcode);
  end;
  logger.reset_session;
  begin
    demo_parameters(null);
    raise_application_error(-20193, 'Order error swallowed');
  exception when others then
    if sqlcode <> -20002 then raise; end if;
    check_error(sqlcode);
  end;
  logger.reset_session;
  begin
    pkg_example.process_order(null);
    raise_application_error(-20194, 'Package error swallowed');
  exception when others then
    if sqlcode <> -20003 then raise; end if;
    check_error(sqlcode);
  end;
  logger.reset_session;
  begin
    demo_buffer(null);
    raise_application_error(-20198, 'Buffer example error swallowed');
  exception when others then
    if sqlcode <> -20004 then raise; end if;
    check_error(sqlcode);
  end;
  if logger.buffer_snapshot is not null then
    raise_application_error(-20199, 'Buffer outlived the failed call');
  end if;
  dbms_output.put_line('All four handlers logged and re-raised their application error');
end;
/
SQL
    ;;
  Reader) cat <<'SQL'
declare
  l_count number;
begin
  select count(distinct scope) into l_count from logger_logs
   where (scope = 'p_demo_procedure' and error_code = -20001)
      or (scope = 'demo_parameters' and error_code = -20002)
      or (scope = 'pkg_example.process_order' and error_code = -20003)
      or (scope = 'demo_buffer' and error_code = -20004 and call_stack like 'ORA-20004%'
          and extra like '%Order loaded%Discount calculated%');
  if l_count <> 4 then raise_application_error(-20195, 'Missing scope or error code'); end if;
  dbms_output.put_line('All four error scopes and codes verified');
  -- The fresh Writer run logs one payment in each demo. Check the
  -- positive controls too, so disabling logging cannot pass this test.
  select count(*) into l_count from logger_logs
   where scope = 'myapp.payments.process' and text = 'Relevant';
  if l_count <> 2 then raise_application_error(-20196, 'Expected both payment messages'); end if;
  select count(*) into l_count from logger_logs
   where (scope = 'myapp.legacy.old_proc' and text = 'Still noisy')
      or (scope = 'myapp.orders.create' and text = 'Not relevant');
  if l_count <> 0 then raise_application_error(-20197, 'Scope filter leaked a message'); end if;
  dbms_output.put_line('Deny and allow scope examples verified');
end;
/
SQL
    ;;
esac
) >"$tmp"
if (( $# == 1 )); then
  cat "$tmp"
else
  mv -T -- "$tmp" "$3"
fi

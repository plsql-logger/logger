#!/usr/bin/env bash
# SQL*Plus only. Use an idle disposable Logger owner with the default DEBUG level.
set -euo pipefail
: "${TEST_CONNECT:?Set TEST_CONNECT to a disposable Logger owner}"
limit=${LOGGER_STEP_TIMEOUT:-30}
[[ $limit =~ ^[1-9][0-9]{0,3}$ ]] || { echo 'Invalid LOGGER_STEP_TIMEOUT' >&2; exit 2; }
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/oracle_cli.sh"
sqlplus -v 2>&1 | grep -q 'SQL\*Plus:' || { echo 'Native SQL*Plus required' >&2; exit 2; }
command -v timeout >/dev/null || { echo 'GNU timeout required' >&2; exit 2; }
tmp=$(mktemp -d)
restore=0
clients=()
cleanup() {
  local rc=$? pid i
  trap - EXIT
  trap '' INT TERM PIPE
  # Close the output readers too. A client might be blocked writing a full FIFO.
  exec 3>&- 4<&- 5>&- 6<&-
  for pid in "${clients[@]}"; do
    for ((i=0; i<20; i++)); do
      kill -0 "$pid" 2>/dev/null || break
      if (( i == 10 )); then kill -TERM "$pid" 2>/dev/null || true; fi
      sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
      echo "SQL*Plus client $pid did not exit" >&2
      kill -KILL "$pid" 2>/dev/null || true
    fi
    wait "$pid" || rc=1
  done
  rm -rf -- "$tmp"
  if (( restore )); then
    # SET_LEVEL can now recreate a committed deletion with the trigger enabled.
    timeout -k 2 "$limit" sqlplus -s /nolog < <(sql_login "$TEST_CONNECT"; cat <<'SQL'
whenever sqlerror exit failure rollback
whenever oserror exit failure rollback
alter trigger biu_logger_prefs enable;
exec logger.set_level('DEBUG')
exit
SQL
) || exit 1
  fi
  if (( rc == 0 )); then echo 'Level visibility checks passed'; fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' INT TERM PIPE

# Keep both sessions open. Acknowledgements order the reads without sleeps.
mkfifo "$tmp"/{wi,wo,ri,ro}
sqlplus -s /nolog <"$tmp/wi" >"$tmp/wo" &
clients+=("$!")
sqlplus -s /nolog <"$tmp/ri" >"$tmp/ro" &
clients+=("$!")
exec 3>"$tmp/wi" 4<"$tmp/wo" 5>"$tmp/ri" 6<"$tmp/ro"
sql_login "$TEST_CONNECT" >&3
sql_login "$TEST_CONNECT" >&5
step() {
  local input=$1 output=$2 line remaining status deadline=$((SECONDS + limit))
  printf '%s\nprompt STEP_OK\n' "$3" >&"$input"
  while (( (remaining = deadline - SECONDS) > 0 )); do
    IFS= read -r -t "$remaining" line <&"$output" || {
      status=$?
      if (( status <= 128 )); then
        echo "SQL*Plus EOF before STEP_OK on fd $output" >&2
        return 1
      fi
      break
    }
    case "$line" in
      STEP_OK) return 0 ;;
      *ORA-*|*SP2-*|*PLS-*) echo "$line" >&2; return 1 ;;
      ?*) echo "$line" ;;
    esac
  done
  echo "SQL*Plus step timed out after ${limit}s waiting for STEP_OK on fd $output" >&2
  return 1
}
write_sql() { step 3 4 "$1"; }
check() {
  local expected=$3
  step "$1" "$2" "declare
    v varchar2(255) := nvl(logger.get_pref('LEVEL'),'MISSING');
    d boolean := logger.ok_to_log(logger.g_debug);
    e boolean := logger.ok_to_log(logger.g_error);
  begin
    if v = '$expected' and d = (v = 'DEBUG') and e = (v <> 'MISSING') then return; end if;
    raise_application_error(-20185,'Expected $expected, got '||v||' or inconsistent gate');
  end;
/"
}
both() {
  check 3 4 "$1"
  check 5 6 "$2"
  echo "Writer $1, reader $2"
}
init="whenever sqlerror exit failure rollback
whenever oserror exit failure rollback
set feedback off
exec dbms_session.clear_identifier"
write_sql "$init"
step 5 6 "$init"
write_sql "declare
  n number;
begin
  select count(*) into n from user_triggers where trigger_name='BIU_LOGGER_PREFS' and status='ENABLED';
  if n <> 1 then raise_application_error(-20186,'Expected enabled preference trigger'); end if;
end;
/"
both DEBUG DEBUG
restore=1
write_sql 'alter trigger biu_logger_prefs disable;'
for action in update delete; do
  if [[ $action == update ]]; then
    change="update logger_prefs set pref_value='ERROR'"
    expected=ERROR
    original=DEBUG
  else
    write_sql 'alter trigger biu_logger_prefs enable;'
    change='delete from logger_prefs'
    expected=MISSING
    original=ERROR
  fi
  for finish in rollback commit; do
    echo "$action / $finish"
    write_sql "$change where pref_type='LOGGER' and pref_name='LEVEL';"
    both "$expected" "$original"
    write_sql "$finish;"
    if [[ $finish == rollback ]]; then both "$original" "$original"; else both "$expected" "$expected"; fi
  done
done
write_sql "exec logger.set_level('DEBUG')"
both DEBUG DEBUG
restore=0
printf 'exit rollback\n' >&3
printf 'exit rollback\n' >&5

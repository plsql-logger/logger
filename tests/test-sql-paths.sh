#!/usr/bin/env bash
# Real SQL*Plus or SQLcl. The nested block only writes to DBMS_OUTPUT.
set -euo pipefail
: "${TEST_CONNECT:?Set TEST_CONNECT to a test connection}"
lib=$(cd "$(dirname "$0")/lib" && pwd)
source "$lib/sqlplus.sh"
source "$lib/admin_env.sh"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
dir="$tmp/path with spaces"
mkdir "$dir"
cat >"$dir/leaf.sql" <<'SQL'
dbms_output.put_line('LOGGER_PATH_OK &1');
SQL
cat >"$dir/child file.sql" <<'SQL'
set serveroutput on
begin
@@leaf.sql
end;
/
SQL
echo '@"&script_dir/child file.sql" "&1"' >"$dir/parent.sql"
sql_exec "$TEST_CONNECT" "$dir/parent.sql" "two words" >"$tmp/out"
grep -Fq 'LOGGER_PATH_OK two words' "$tmp/out" || { cat "$tmp/out"; exit 1; }
rm "$dir/child file.sql"
for script in parent.sql missing.sql; do
  if sql_exec "$TEST_CONNECT" "$dir/$script" "two words" >"$tmp/out"; then
    echo "Missing file went undetected for $script" >&2
    exit 1
  fi
  grep -Eq 'SP2-0310|O/S Message:' "$tmp/out" || { cat "$tmp/out"; exit 1; }
done
# Exercise the provisioning helper too. Use an ordinary nested script,
# independent of SQL*Plus path handling inside a PL/SQL block.
printf '@@absent.sql\nprompt REACHED_AFTER_MISSING\n' >"$tmp/outer.sql"
for runner in sql_exec run_sql_script; do
  for script in missing.sql outer.sql; do
    if "$runner" "$TEST_CONNECT" "$tmp/$script" >"$tmp/out" 2>&1; then
      echo "$runner accepted $script" >&2
      exit 1
    fi
    grep -Eq 'SP2-0310|O/S Message:' "$tmp/out" || { cat "$tmp/out"; exit 1; }
  done
done

# A refused connection must stop before any further input is consumed.
# Use a closed local port, never a bad password on the supplied account.
rc=0
SQL_CLI=$(oracle_sql_cmd)
export SQL_CLI
timeout -k 2 45 bash -c '. "$1/oracle_cli.sh"; sql_client "probe/probe@//127.0.0.1:1/unreachable"' \
  _ "$lib" >"$tmp/login" 2>&1 <<'SQL' || rc=$?
prompt REACHED_AFTER_LOGIN
exit success
SQL
if (( rc == 0 || rc >= 124 )) || grep -q REACHED_AFTER_LOGIN "$tmp/login" ||
   ! grep -Eq 'ORA-12541|ORA-17002|Connection refused' "$tmp/login"; then
  cat "$tmp/login" >&2
  echo "Unexpected failed login result ($rc)" >&2
  exit 1
fi
echo 'SQL path checks passed'

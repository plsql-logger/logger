#!/usr/bin/env bash
# Real Oracle, dedicated regular owner only. Inject errors in temporary copies.
set -euo pipefail
: "${TEST_CONNECT:?Set TEST_CONNECT to a disposable Logger owner}"
dir=$(cd "$(dirname "$0")" && pwd)
source "$dir/lib/sqlplus.sh"
root=$(mktemp -d)
tmp="$root/regression test"
mkdir "$tmp"
trap 'rm -rf -- "$root"' EXIT
ln -s "$dir/lib" "$dir/sql" "$tmp/"
cat >"$tmp/check.sql" <<'SQL'
declare
  n number;
begin
  select count(*) into n from user_objects where object_name in
    ('LOGGER_FGA_PROBE','LOGGER_FGA_HANDLER','LOGGER_DEEP_LOG_INFO',
     'LOGGER_DEEP_RECURSE_FOR_OVERSIZED_ERROR_BACKTRACE','LOGGER_TEST_ERROR_PLUGIN',
     'LOGGER_UNIT_NAME_' || rpad('X',108,'X'));
  if n <> 0 or nvl(logger.get_pref('PLUGIN_FN_ERROR'),'?') <> 'NONE' then
    raise_application_error(-20181, 'Regression fixtures or plugin registration survived');
  end if;
end;
/
SQL
for point in registered probe assertion; do
  awk -v point="$point" '
    point=="registered" && /^exec logger_configure;/ {
      print "exec raise_application_error(-20182,\047registered\047)"
      injected++
    }
    point=="probe" && /probe\(\0474000 bytes\047/ {
      print "    raise_application_error(-20182,\047probe\047);"
      injected++
    }
    point=="assertion" && /-- Summary/ {
      print "  test_asserts.fail(\047injected assertion\047);"
      injected++
    }
    {print}
    END {if (injected != 1) exit 1}
  ' "$dir/logger_regression_test.sql" >"$tmp/logger_regression_test.sql"
  if run_regression_sql "$TEST_CONNECT" "$tmp" >"$tmp/log" 2>&1; then
    echo "Expected failure at $point" >&2
    exit 1
  fi
  expected="ORA-20182: $point"
  if [[ $point == assertion ]]; then expected='ORA-20000: 1 test(s) failed'; fi
  if ! grep -Fq "$expected" "$tmp/log" || grep -Fq 'Regression cleanup failed' "$tmp/log"; then
    tail -25 "$tmp/log"
    exit 1
  fi
  sql_exec "$TEST_CONNECT" "$tmp/check.sql"
  echo "Regression cleanup passed: $point"
done
# The cleanup DDL commits the deliberately damaged fixture. Restore NONE
# in a separate connection before evaluating the injected failure.
cat >"$tmp/missing.sql" <<'SQL'
create table logger_fga_probe (id number);
delete from logger_prefs where pref_type='LOGGER' and pref_name='PLUGIN_FN_ERROR';
@"&script_dir/sql/logger/cleanup_regression.sql"
SQL
cat >"$tmp/restore.sql" <<'SQL'
exec logger.set_pref('LOGGER','PLUGIN_FN_ERROR','NONE')
commit;
SQL
rc=0
sql_exec "$TEST_CONNECT" "$tmp/missing.sql" >"$tmp/log" || rc=$?
sql_exec "$TEST_CONNECT" "$tmp/restore.sql"
if (( rc == 0 )) || ! grep -Fq 'Missing LOGGER.PLUGIN_FN_ERROR' "$tmp/log"; then
  cat "$tmp/log"
  exit 1
fi
sql_exec "$TEST_CONNECT" "$tmp/check.sql"
echo 'Regression cleanup passed: missing preference'

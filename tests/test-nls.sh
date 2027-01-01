#!/usr/bin/env bash
# Run only against an idle disposable regular owner. Tests commit preferences.
set -euo pipefail
: "${TEST_CONNECT:?Set TEST_CONNECT to a disposable Logger owner}"
dir=$(cd "$(dirname "$0")" && pwd)
. "$dir/lib/sqlplus.sh"
for setting in '.,' ',.'; do
  echo "Testing NLS_NUMERIC_CHARACTERS=$setting"
  sql_exec "$TEST_CONNECT" "$dir/sql/logger/test_numeric_characters.sql" "$setting"
done
echo "Testing NLS_COMP=LINGUISTIC with a custom preference type"
sql_exec "$TEST_CONNECT" "$dir/sql/logger/test_error_history_nls.sql"

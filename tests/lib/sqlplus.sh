. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/oracle_cli.sh"

sql_exec() (
  local conn="$1" script="$2"
  shift 2
  local script_dir
  # SQL*Plus splits the inherited path of @@ at spaces. SQLcl needs
  # absolute parent paths for @@ inside a PL/SQL block. Alias only the
  # directory so both clients can still resolve sibling scripts.
  script_dir="$(cd "$(dirname "$script")" && pwd)" || return 1
  if [[ $script_dir == *[[:space:]]* ]]; then
    local tmp
    # Not TMPDIR. It could contain a space as well.
    tmp=$(mktemp -d /tmp/logger-sql.XXXXXXXX) || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    ln -s "$script_dir" "$tmp/scripts" || return 1
    script_dir="$tmp/scripts"
  fi
  script="$script_dir/${script##*/}"
  local invocation="@\"$script\"" arg
  for arg in "$@"; do
    invocation+=" \"${arg//\"/\"\"}\""
  done
  # SQLcl continues when an @@ file inside a PL/SQL block is missing. Such
  # scripts can produce SP2-0310 with a successful client exit.
  local -a status
  sql_client "$conn" 2>&1 <<EOF | awk '/^[[:space:]]*SP2-0310:/ {missing=1} {print} END {exit missing+0}'
set verify off
WHENEVER SQLERROR EXIT FAILURE
whenever oserror exit failure rollback
define script_dir = "$script_dir"
$invocation
exit
EOF
  status=("${PIPESTATUS[@]}")
  if (( status[0] )); then return "${status[0]}"; fi
  return "${status[1]}"
)

# Identical to sql_exec; the distinct name documents call sites that consume
# stdout via command substitution rather than running purely for side effects.
sql_capture() {
  sql_exec "$@"
}

run_sql_script_test() {
  local scenario="$1" conn="$2" script="$3" label="$4"
  local rc=0 out
  out=$(sql_capture "$conn" "$script") || rc=$?
  printf '%s\n' "$out"
  if [ $rc -ne 0 ]; then
    fail "$scenario: $label failed (exit $rc)"
  else
    pass "$scenario: $label"
  fi
}

# LOGGER_CONFIGURE may already have committed the plugin registration.
# Retry teardown in a new connection even when SQL*Plus exited mid-script.
run_regression_sql() (
  local conn=$1 dir=$2
  regression_exit() {
    local rc=$?
    trap - EXIT
    if (( rc != 0 )); then
      sql_exec "$conn" "$dir/sql/logger/cleanup_regression.sql" ||
        echo 'Regression cleanup failed. Check PLUGIN_FN_ERROR and test objects.' >&2
    fi
    exit "$rc"
  }
  trap regression_exit EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  sql_exec "$conn" "$dir/logger_regression_test.sql"
)

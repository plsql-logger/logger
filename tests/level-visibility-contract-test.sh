#!/usr/bin/env bash
# No database. Exercise stuck peers and the deadline with a fake SQL*Plus.
set -euo pipefail
dir=$(cd "$(dirname "$0")" && pwd)
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
export PATH="$root:$PATH" TEST_CONNECT=fake LOGGER_STEP_TIMEOUT=1 TMPDIR="$root"
cat >"$root/sqlplus" <<'MOCK'
#!/usr/bin/env bash
[[ $1 != -v ]] || { echo 'SQL*Plus: mock'; exit; }
while IFS= read -r line; do
  [[ $line == 'prompt STEP_OK' ]] || continue
  case $MODE in
    eof) exit 1 ;;
    full) echo ORA-20185; exec yes overflow ;;
    noisy) for i in {1..20}; do echo progress; sleep 0.2; done; exit 1 ;;
    stuck) trap '' TERM; exec sleep 15 ;;
  esac
done
MOCK
chmod +x "$root/sqlplus"
for mode in eof full noisy stuck; do
  rc=0
  MODE="$mode" timeout -k 2 7 "$dir/test-level-visibility.sh" >"$root/log" 2>&1 || rc=$?
  case $mode in
    eof) expected='EOF before STEP_OK' ;;
    full) expected='ORA-20185' ;;
    noisy|stuck) expected='step timed out' ;;
  esac
  if [[ $rc != 1 ]] || ! grep -Fq "$expected" "$root/log" || compgen -G "$root/tmp.*" >/dev/null; then
    echo "$mode: unexpected result $rc" >&2
    tail "$root/log" >&2
    exit 1
  fi
  echo "FIFO check passed: $mode"
done

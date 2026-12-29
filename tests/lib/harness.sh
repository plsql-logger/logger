log()  { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
pass() { PASS_COUNT=$((PASS_COUNT+1)); RESULTS+=("PASS: $*"); printf '[PASS] %s\n' "$*"; }
fail() { FAIL_COUNT=$((FAIL_COUNT+1)); RESULTS+=("FAIL: $*"); printf '[FAIL] %s\n' "$*" >&2; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
hr()   { printf '%.0s─' {1..76}; printf '\n'; }
timing_event() {
  [ -n "${LOGGER_TEST_TIMING_LOG:-}" ] || return 0
  # One short append keeps records intact when parallel lanes report together.
  printf '%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOGGER_TEST_TIMING_LOG"
}


time_phase() {
  local elapsed=$(( $(date +%s) - $2 ))
  PHASE_TIMINGS+=("$(printf '%3dm %02ds  %s' "$((elapsed/60))" "$((elapsed%60))" "$1")")
  timing_event "${PREFIX:-test}/${SCENARIO:-all} phase $1 finished elapsed=${elapsed}s"
}

# A successful subprocess without a complete result is not a successful suite.
# Never evaluate count file contents as shell expressions.
add_suite_result() {
  local file=$1 status=$2
  local -a lines=()
  if [[ -f $file ]] && mapfile -t lines <"$file" && (( ${#lines[@]} == 2 )) &&
      [[ ${lines[0]} =~ ^PASS_COUNT=(0|[1-9][0-9]{0,8})$ &&
         ${lines[1]} =~ ^FAIL_COUNT=(0|[1-9][0-9]{0,8})$ ]]; then
    local passed=${lines[0]#*=} failed=${lines[1]#*=}
    TOTAL_PASS=$((TOTAL_PASS + passed))
    if (( failed > 0 )); then
      TOTAL_FAIL=$((TOTAL_FAIL + failed))
      return
    fi
    if (( status == 0 && passed > 0 )); then return; fi
  fi
  echo "Missing, invalid or unsuccessful suite result: $file (exit $status)" >&2
  TOTAL_FAIL=$((TOTAL_FAIL + 1))
}

#!/usr/bin/env bash
# Static contracts for performance setup/warm-up orchestration (no Oracle needed).
# Copyright (C) 2026 Roland Detterbeck
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUNNER="$REPO_ROOT/tests/run-performance-tests.sh"
FRESH_RUNNER="$REPO_ROOT/tests/run-performance-tests-fresh.sh"
WARMUP="$REPO_ROOT/tests/logger_performance_warmup.sql"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

grep -qi "^set linesize 32767" "$REPO_ROOT/tests/logger_performance_workload.sql" ||
  fail "SQL*Plus must keep worker and bucket timing records on one line"

for script in "$RUNNER" "$FRESH_RUNNER"; do
  if grep -Eq 'fixtures/|--reverse|download_cached_release|https?://|prepare_[0-9]+' "$script"; then
    fail "performance must measure only the current build"
  fi
done
grep -q 'logger_performance_warmup.sql' "$RUNNER" ||
  fail "warm-up must use the batched SQL driver"

core_iterations=$(sed -n 's/^PERF_ITERATIONS=//p' "$RUNNER" | head -1)
fresh_iterations=$(sed -n 's/^PERF_ITERATIONS=//p' "$FRESH_RUNNER" | head -1)
[ "$core_iterations" = "1000" ] || fail "core measurement default must be 1000"
[ "$fresh_iterations" = "$core_iterations" ] ||
  fail "fresh and core measurement defaults must match"

for workload in debug_plain info_params error_stack timer_no_table mixed_write scope_filtered; do
  [ "$(grep -c " $workload 1$" "$WARMUP")" -eq 1 ] ||
    fail "warm-up driver must run $workload exactly once"
done

echo "performance harness contract test passed"

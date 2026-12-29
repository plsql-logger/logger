#!/usr/bin/env bash
set -euo pipefail

# Regression test for two SQLcl '@include' bugs found 2026-09-04 while
# consolidating the six hand-rolled test scripts' duplicated assertion
# helpers:
#
# 1. ORA-17104: SQLcl's script parser loses track of a still-open 'declare'
#    block when a bare '@lib/foo.sql' include appears mid-buffer (fed
#    through stdin), and submits an empty statement instead of splicing the
#    file in. Fixed by never nesting '@lib/...' inside an open PL/SQL block:
#    the helpers now live in a package (test_asserts,
#    tests/lib/test_asserts_pkg.sql) included once at the very top of each
#    script, before any 'declare'/'begin' opens a block.
#
# 2. PLS-00201 'TEST_ASSERTS.RESET must be declared': even at that top-level
#    position, a *relative* '@lib/...' path silently failed to resolve for
#    the outer script when it was itself loaded through a heredoc/stdin '@'
#    (as tests/lib/sqlplus.sh's sql_exec() does) rather than run
#    interactively — the include was skipped, so the package was never
#    created, and WHENEVER SQLERROR never caught it because file-not-found
#    is a SQL*Plus-level warning, not a SQL error. Fixed by having sql_exec()
#    DEFINE an absolute-path substitution variable (script_dir) and having
#    every include reference '@"&script_dir/lib/..."' instead of a bare
#    relative path.
#
# 3. ORA-01031 'insufficient privileges' on 'create or replace package
#    test_asserts': the consumer/demo test users only get CREATE SESSION +
#    CREATE SYNONYM (tests/lib/create_consumer_user.sql), mirroring a real
#    Logger consumer's minimal footprint -- no CREATE PROCEDURE. But unlike
#    the real logger package (shared product code, one owner schema serving
#    many consumers via GRANT+synonym), test_asserts is disposable test
#    scaffolding scoped to whichever schema is running its own test suite,
#    so it's simplest for each schema -- consumer schemas included -- to
#    own its own copy. Fixed by granting CREATE PROCEDURE to the consumer
#    user at creation time.
#
# 4. PLS-00201 'CHECK_EQ must be declared' in logger_consumer_test.sql: the
#    bulk sed rename that added the 'test_asserts.' prefix everywhere used a
#    '\bcheck_eq\(' pattern with no gap allowed between the name and '(', so
#    it missed calls column-aligned with extra spaces before the paren
#    (e.g. "check_eq     ('...")). Fixed by re-running the rename allowing
#    whitespace before '('. The check below catches any identifier from the
#    same call list, at any distance from '(', not already qualified with
#    'test_asserts.'.
#
# This test checks all four invariants statically, without needing a live
# SQLcl or database.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

[[ -f "$SCRIPT_DIR/lib/test_asserts_pkg.sql" ]] || fail "tests/lib/test_asserts_pkg.sql is missing"
grep -q 'define script_dir = ' "$SCRIPT_DIR/lib/sqlplus.sh" || \
  fail "tests/lib/sqlplus.sh: sql_exec() no longer defines the script_dir substitution variable"
[[ ! -f "$SCRIPT_DIR/lib/test_asserts.sql" ]] || \
  fail "tests/lib/test_asserts.sql (the old spliced-in fragment) should have been removed"
grep -qi 'GRANT CREATE PROCEDURE TO &consumer_user' "$SCRIPT_DIR/lib/create_consumer_user.sql" || \
  fail "tests/lib/create_consumer_user.sql no longer grants CREATE PROCEDURE (needed for consumer schemas to create their own test_asserts_pkg.sql copy)"

grep -q 'create or replace package test_asserts as' "$SCRIPT_DIR/lib/test_asserts_pkg.sql" || \
  fail "test_asserts_pkg.sql is missing the package spec"
grep -q 'create or replace package body test_asserts as' "$SCRIPT_DIR/lib/test_asserts_pkg.sql" || \
  fail "test_asserts_pkg.sql is missing the package body"

for f in logger_debug_test.sql logger_noop_test.sql logger_test.sql logger_runtime_test.sql \
         logger_consumer_test.sql logger_permissions_test.sql \
         logger_regression_test.sql; do
  script="$SCRIPT_DIR/$f"

  if grep -qE '^[[:space:]]*@"&script_dir/' "$script"; then
    include_line="$(grep -nE '^[[:space:]]*@"&script_dir/' "$script" | head -1 | cut -d: -f1)"
    grep -q '^[[:space:]]*@"&script_dir/lib/test_asserts_pkg\.sql"[[:space:]]*$' <(sed -n "${include_line}p" "$script") || \
      fail "$f: unexpected @\"&script_dir/ include at line $include_line (expected lib/test_asserts_pkg.sql)"
  else
    fail "$f: missing @\"&script_dir/lib/test_asserts_pkg.sql\" include (a bare relative '@lib/...' path is known to silently fail to resolve, see header comment)"
  fi

  # The include must sit before any block opens (top-level), never nested
  # inside an open 'declare'/'begin' — that nesting is exactly what broke
  # under SQLcl.
  declare_line="$(grep -nE '^[[:space:]]*declare[[:space:]]*$' "$script" | head -1 | cut -d: -f1)"
  begin_line="$(grep -nE '^[[:space:]]*begin[[:space:]]*$' "$script" | head -1 | cut -d: -f1)"
  first_block_line="${declare_line:-$begin_line}"
  if [[ -n "$first_block_line" ]] && [[ "$include_line" -ge "$first_block_line" ]]; then
    fail "$f: @lib/test_asserts_pkg.sql include at line $include_line is not before the first declare/begin at line $first_block_line"
  fi

  # No leftover local copy of the helpers this package now owns (regression
  # against reintroducing the pre-dedup, six-times-copied version).
  if grep -qE '^[[:space:]]*procedure[[:space:]]+(pass|fail|check_true|check_eq|check_null|check_not_null|section)[[:space:]]*\(' "$script"; then
    fail "$f: has a local redeclaration of a test_asserts procedure"
  fi

  grep -q 'test_asserts\.reset' "$script" || fail "$f: never calls test_asserts.reset"

  # No unqualified call left behind, including ones with whitespace between
  # the name and '(' (column-aligned calls) that a naive '\bname\(' rename
  # regex misses.
  if grep -nE '(^|[^.A-Za-z0-9_])(pass|fail|check_true|check_eq|check_null|check_not_null|section|log_count|last_row)[[:space:]]*\(' "$script"; then
    fail "$f: has an unqualified call to a test_asserts procedure/function (missing 'test_asserts.' prefix)"
  fi
done

printf 'test_asserts package contract test passed\n'

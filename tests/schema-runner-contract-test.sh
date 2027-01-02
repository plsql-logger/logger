#!/usr/bin/env bash
# Verify CLI routing, packaging and error propagation without a database.
# This intentionally simulates client output, not Oracle's SQL semantics.
set -Eeuo pipefail
trap 'echo "FAIL $0:$LINENO: $BASH_COMMAND" >&2' ERR
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
# Optional APEX tests require a real workspace. Keep their documented
# invocation and positional parameters in sync even on non-APEX builds.
for name in isolation secrets; do
  script="tests/sql/logger/test_apex_$name.sql"
  args=$(awk -v path="@$script" '$1 == path {print NF-1}' "$repo/tests/README.md")
  [[ $args =~ ^[1-9][0-9]*$ ]]
  [[ $(grep -oE '&[0-9]+' "$repo/$script" | sort -uV) == "$(seq -f '&%g' "$args")" ]]
done
cd "$root"
cp -R "$repo"/{source,docs,LICENSE,README.md,CHANGELOG.md,CONTRIBUTING.md,VERSION} .
mkdir build tests bin
cp "$repo/build/"{build,build-fresh}.sh build/
cp -R "$repo/tests"/{lib,sql,README.md,provision-test-env.sh,cleanup-test-env.sh,run-tests.sh,run-tests-against-db.sh,run-performance-tests.sh,*.sql} tests/
# A missing client must fail before even consulting the container runtime.
mkdir preflight
ln -s "$(command -v dirname)" preflight/dirname
printf '#!/bin/sh\necho called >podman-called\nexit 1\n' >preflight/podman
chmod +x preflight/podman
if SQL_CLI='' PATH="$root/preflight" "$BASH" build/build-fresh.sh >preflight.log 2>&1; then false; fi
grep -q 'Required Oracle SQL client' preflight.log
[[ ! -e podman-called ]]

# Keep the one known compiler diagnostic visible and local to the legacy trigger.
(
  source tests/lib/legacy_311.sh
  cat >legacy.log <<'LOG'
BEGIN 3.1.1 BIU_LOGGER_PREFS
Warning: Trigger created with compilation errors.
6/5   PLS-00049: bad bind variable 'NEW.PREF_TYPE'
END 3.1.1 BIU_LOGGER_PREFS
3.1.1 objects valid
LOG
  check_311_log <legacy.log >classified.log
  grep -q 'Known 3.1.1 diagnostic' classified.log
  grep -q 'PLS-00049:' classified.log
  for change in 's/NEW.PREF_TYPE/NEW.OTHER/' 's/BIU_LOGGER_PREFS/OTHER_TRIGGER/' \
                '/objects valid/d' '3a 7/8 PLS-00201: undeclared name' \
                "5a 6/5 PLS-00049: bad bind variable 'NEW.PREF_TYPE'" \
                '$a ORA-00942: missing table' '$a Warning: Trigger created with compilation errors.'; do
    sed "$change" legacy.log >bad.log
    if check_311_log <bad.log >/dev/null 2>&1; then
      echo "Unexpected 3.1.1 log accepted: $change" >&2
      exit 1
    fi
  done
)

# An explicit client wins over the default, and a broken one never falls back.
mkdir clients
printf '#!/bin/sh\necho "SQLcl: mock"\n' >clients/sql
printf '#!/bin/sh\necho "SQL*Plus: mock"\n' >clients/sqlplus
chmod +x clients/sql clients/sqlplus
(
  source tests/lib/oracle_cli.sh
  export PATH="$root/clients:$PATH"
  [[ $(SQL_CLI='' oracle_sql_cmd) == sql ]]
  [[ $(SQL_CLI=sqlplus oracle_sql_cmd) == sqlplus ]]
  if SQL_CLI=missing_client oracle_sql_cmd >client.out 2>client.log; then false; fi
  [[ ! -s client.out ]]
  grep -q missing_client client.log
  # SQL*Plus would skip these logins and report success.
  for conn in user@db nothing user@//host/db $'u/p@db\nselect 1'; do
    if SQL_CLI=true sql_client "$conn" </dev/null 2>client.log; then false; fi
    grep -Fq 'Invalid connection' client.log
  done
  consume_input() { cat >/dev/null; }
  for conn in /@alias '/ as sysdba' 'u/p@w@db' 'u[p]/x@//host/db' '"a@b"/x@db'; do
    SQL_CLI=consume_input sql_client "$conn" </dev/null
  done
)

# Only version fields may reach the run log, even if a client echoes its login.
(
  source tests/lib/oracle_cli.sh
  mock_plus() {
    if [[ $1 == -v ]]; then
      printf 'SQL*Plus: Release 19.0.0.0.0 - Production\nVersion 19.33.0.0.0\n'
      return
    fi
    cat
    echo 'ENV VERSION_FULL=19.33.0.0.0'
    echo 'ENV COMPATIBLE=19.0.0'
    echo 'ENV APEX=26.1.5'
    echo 'ENV APEX=26.1.5 private'
  }
  SQL_CLI=mock_plus log_test_versions 'user/private@db' >versions.log
  grep -Fxq 'SQL client: SQL*Plus 19.33.0.0.0' versions.log
  grep -Fxq 'Database: VERSION_FULL=19.33.0.0.0 COMPATIBLE=19.0.0 APEX=26.1.5' versions.log
  [[ $(wc -l <versions.log) == 2 ]]
  no_apex() {
    if [[ $1 == -v ]]; then echo 'SQLcl: Release 26.3.2.0 Production'; return; fi
    cat >/dev/null
    printf 'ENV VERSION_FULL=23.26.3.0.0\nORA-00942: table or view does not exist\n'
  }
  APEX_PRESENT=FALSE SQL_CLI=no_apex log_test_versions /@test >versions.log
  grep -Fxq 'Database: VERSION_FULL=23.26.3.0.0 COMPATIBLE=unknown APEX=not detected' versions.log
  broken_client() { echo 'unexpected private diagnostics' >&2; return 1; }
  SQL_CLI=broken_client log_test_versions 'user/private@db' >versions.log 2>&1
  grep -Fxq 'SQL client: unknown' versions.log
  grep -Fxq 'Database: VERSION_FULL=unknown COMPATIBLE=unknown APEX=unknown' versions.log
  [[ $(wc -l <versions.log) == 2 ]]
)

# Only an explicit FALSE may skip partition checks.
(
  source tests/lib/oracle_cli.sh
  option_client() { cat >/dev/null; echo "$option"; }
  SQL_CLI=option_client
  option=' FALSE  '
  if has_partitioning /@test; then false; fi
  option=TRUE
  has_partitioning /@test
  option=unknown
  has_partitioning /@test
)

# The login travels on stdin and the client status survives.
(
  source tests/lib/oracle_cli.sh
  status_client() { [[ $* == '-s /nolog' ]] || return 9; cat >client.in; return 7; }
  rc=0
  SQL_CLI=status_client sql_client 'u/p&w@db as sysdba' <<<'select 1 from dual;' || rc=$?
  [[ $rc == 7 ]]
  grep -Fqx 'connect u/p&w@db as sysdba' client.in
  [[ $(tail -n 1 client.in) == 'select 1 from dual;' ]]
)

# Some clients report a missing include but exit successfully.
(
  source tests/lib/sqlplus.sh
  missing_script_client() {
    cat >/dev/null
    echo 'SP2-0310: unable to open file "child.sql"'
  }
  if SQL_CLI=missing_script_client sql_exec /@test tests/logger_test.sql >missing.log; then false; fi
  grep -q SP2-0310 missing.log
)

export PATH="$root/bin:$PATH" TRACE="$root/trace" SQL_CLI=sql
export TEST_VERSION
TEST_VERSION="$(<VERSION)"
cat >bin/sql <<'MOCK'
#!/usr/bin/env bash
set -eu
if [[ $1 == -v ]]; then echo 'SQLcl: Release 26.3.2.0 Production Build: 26.3.2.330.1443'; exit; fi
# Credentials must arrive on stdin, never in the visible argument list.
[[ $* == '-s /nolog' ]] || { echo "Unexpected client arguments: $*" >&2; exit 3; }
input="$(cat)"
connect=$(sed -n 's/^connect //p' <<<"$input" | head -1)
[[ $connect == /@test || $connect == SAME_* ]] || exit 3
input=$(sed '1,/^whenever oserror continue$/d' <<<"$input")
echo "$input" >>"$TRACE"
# Inject one failure only. A second call would succeed and mask the first.
if [[ -n ${FAIL_ONCE:-} && $input == *"$FAIL_ONCE"* && ! -e $TRACE.failed ]]; then
  touch "$TRACE.failed"
  exit 42
fi
if [[ -n ${FINAL_MARKER:-} && $input == *uninstall_logger.sql* && $input != *gen_uninstall.sql* ]]; then
  echo "$FINAL_MARKER"
fi
case "$input" in
  *'regexp_like(username,'*) echo "${COLLISIONS:-0}" ;;
  *'from dba_tablespaces'*) echo "${SPACE_COLLISIONS:-0}" ;;
  *'select sys_context('*ISDBA*) echo "${ISDBA:-TRUE}" ;;
  *db_create_file_dest*) echo TRUE ;;
  *DEFAULT_PERMANENT_TABLESPACE*) echo USERS ;;
  *DEFAULT_TEMP_TABLESPACE*) echo TEMP ;;
  *create_test_tablespaces.sql*) echo 'Created tablespace SAME_DATA' ;;
  *'/create_'*'user.sql" "'"${TAKEN_USER:-none}"'"'*) echo 'ORA-01920: user name conflicts'; exit 1 ;;
  *drop_user.sql*) exit "${DROP_RC:-0}" ;;
  *create_consumer_user.sql*) exit "${CREATE_RC:-0}" ;;
  *'Build requires an empty'*) exit "${PREFLIGHT_RC:-0}" ;;
  *gen_no_op.sql*) printf 'create or replace\npackage body logger\n\nend logger;\n\n/\n' >"$(awk '/^@.*gen_no_op.sql / {print $2}' <<<"$input")" ;;
  *gen_uninstall.sql*) echo 'mock uninstall' >"$(cut -d"'" -f2 <<<"$(grep '^define output_file' <<<"$input")")" ;;
  *SMOKE-REF-001*) printf 'p_ref_id stored correctly: SMOKE-REF-001\nset_ref_id stored correctly: SESSION-REF-001\ntime_stamp is UTC.\nLogger version: %s\n' "${SMOKE_VERSION:-$TEST_VERSION}" ;;
  *'SELECT plsql_optimize_level'*) echo 2 ;;
  *'SELECT plsql_ccflags'*) echo 'APEX:TRUE,LOGGER_DEBUG:FALSE,LOGGER_PLUGIN_ERROR:TRUE' ;;
  *'SELECT '\''CCFLAGS='*) printf 'CCFLAGS=APEX:TRUE,LOGGER_DEBUG:FALSE,LOGGER_PLUGIN_ERROR:TRUE\nCLEAN_FLAGS=2\nINVALID=0\n' ;;
  *'SELECT '\''UNIT_NAME='*) printf 'UNIT_NAME=DEMO.LOGGER_STACK_PROBE\nLINE_NO=1\n' ;;
  *logger_performance_workload.sql*) echo 'PERF_WORKER_RESULT elapsed_seconds=0.012345' ;;
  *'COUNT(1) cnt FROM logger_logs'*) printf 'debug_plain %s\ninfo_params 20\nerror_stack 20\ntimer_no_table 0\nmixed_write 42\nscope_filtered 0\nsuppressed 0\n' "${DEBUG_ROWS:-20}" ;;
esac
MOCK
chmod +x bin/sql
if PREFLIGHT_RC=1 build/build.sh --connect /@test >blocked.log; then false; fi
if grep -q '^@' "$TRACE"; then echo 'SQL run after preflight failed'; exit 1; fi
# Local files that Git ignores must not reach the release.
mkdir docs/.private docs/_tmp
for file in docs/TODO.md docs/.private/note.md docs/_tmp/note.md source/scripts/_tmp_probe.sql source/scripts/login.sql docs/run.log docs/assets/extra.svg docs/banner.svg source/scripts/logo.svg; do
  echo local >"$file"
  if build/build.sh --connect /@test >blocked.log 2>&1; then echo "Build would ship $file"; exit 1; fi
  grep -q 'unexpected files would be shipped' blocked.log
  rm "$file"
done
ln -s "$PWD/VERSION" source/scripts/linked.sql
if build/build.sh --connect /@test >blocked.log 2>&1; then echo 'Build would ship a link'; exit 1; fi
grep -q 'unexpected files would be shipped' blocked.log
rm source/scripts/linked.sql; rmdir docs/.private docs/_tmp
mkdir foreign expanded
echo keep >foreign/sentinel
ln -s expanded linked
build_product() {
  build/build.sh --connect /@test --output-zip product.zip --output-dir "$1" >build.log 2>&1
}
# Buffer all output until EOF to reproduce a late client diagnostic.
export REAL_TEE
REAL_TEE=$(command -v tee)
cat >bin/tee <<'MOCK'
#!/usr/bin/env bash
set -eu
cat >"$TRACE.buffer"
sleep 0.1
"$REAL_TEE" "$@" <"$TRACE.buffer"
MOCK
chmod +x bin/tee
for marker in 'SP2-0042: unexpected command' 'Error report -' 'ORA-20000: failed'; do
  if FINAL_MARKER="$marker" build_product rejected || [[ -e product.zip || -e rejected ]]; then false; fi
  grep -Fq 'build log contains error markers' build.log
done
rm bin/tee
# Mutate only this disposable source copy. A rejected build must report the
# expected guard error and must never publish an artifact.
reject_template() {
  local file=$1 edit=$2 message=$3
  sed "$edit" "$repo/$file" >"$file"
  if build_product rejected || [[ -e product.zip || -e rejected ]] || ! grep -Fq "$message" build.log; then
    cat build.log
    echo "Expected guard rejection: $file ($edit)"
    exit 1
  fi
  cp "$repo/$file" "$file"
}
for file in source/install/check_{schema,indexes}.sql; do
  reject_template "$file" '/@LOGGER_.*_MODE@/d' 'Invalid guard template'
  reject_template "$file" '/@LOGGER_.*_MODE@/p' 'Invalid guard template'
  reject_template "$file" '/^\/$/d' 'Invalid guard template'
  reject_template "$file" '/^declare$/a /' 'Invalid guard template'
done
validator=source/procedures/validate_logger.sql
reject_template "$validator" '/@LOGGER_VALIDATION_BLOCKS@/d' 'Expected exactly one'
reject_template "$validator" '/@LOGGER_VALIDATION_BLOCKS@/p' 'Expected exactly one'
reject_template "$validator" '/@LOGGER_VALIDATION_BLOCKS@/d; /^end validate_logger;/a @LOGGER_VALIDATION_BLOCKS@' 'Invalid guard layout'
reject_template build/build.sh 's/if (mode != "VALIDATE") print/print/' 'Invalid guard layout'
reject_template build/build.sh 's/guard_block CREATE check_indexes/guard_block INSTALL check_indexes/' 'Invalid guard layout'
reject_template build/build.sh 's/guard_header NOOP/guard_header INSTALL/' 'Invalid guard layout'
reject_template build/build.sh 's/guard_header UNINSTALL/guard_header INSTALL/' 'Invalid guard layout'

# Formatting changes in the templates must not break the build.
sed -i 's/:= @LOGGER_/:=  @LOGGER_/' source/install/check_indexes.sql
sed -i 's/^begin$/  begin  /' "$validator"
build_product reformatted
cp "$repo/source/install/check_indexes.sql" source/install/
cp "$repo/$validator" "$validator"

if build_product foreign || build_product linked/; then false; fi
[[ -L linked && $(<foreign/sentinel) == keep ]]
build_product expanded
build_product expanded
echo keep >expanded/.sentinel
if build_product expanded; then false; fi
[[ $(<expanded/.sentinel) == keep ]]
if unzip -Z1 product.zip | grep -Fxq .logger-build; then false; fi
# macOS has no GNU tools: reject the options that its versions do not know.
mkdir plain
for tool in sed mv realpath tar sha256sum mktemp; do
  printf '#!/usr/bin/env bash\ntool=%s real=%q\n' "$tool" "$(command -v "$tool")" >"plain/$tool"
  cat >>"plain/$tool" <<'MOCK'
case "$tool $*" in
  'sed -i'*|'mv -T'*|realpath*|'tar --'*|sha256sum*) echo "$tool: GNU option $1" >&2; exit 64 ;;
  mktemp*XXX*[!X]) echo "$tool: suffix after XXXXXX" >&2; exit 64 ;;
esac
exec "$real" "$@"
MOCK
done
chmod +x plain/*
for round in new unchanged; do
  if ! PATH="$PWD/plain:$PATH" build_product portable; then
    cat build.log; echo "Build needs GNU tools ($round directory)"; exit 1
  fi
done
refuse_portable() {
  if PATH="$PWD/plain:$PATH" build_product portable; then echo "Accepted: $1"; exit 1; fi
  grep -q 'Refusing unsafe or modified' build.log
}
mkdir portable/empty
refuse_portable 'new directory'
rmdir portable/empty
chmod u+x portable/VERSION
refuse_portable 'changed permissions'
chmod u-x portable/VERSION
# ".." after a symlink leaves the target of the link, not its parent.
ln -s portable/docs jump
if PATH="$PWD/plain:$PATH" build/build.sh --connect /@test --output-zip "$PWD/jump/../inside.zip" \
    --output-dir portable >build.log 2>&1; then
  echo 'Accepted a ZIP inside the output directory'; exit 1
fi
grep -q 'Refusing unsafe or modified' build.log
[[ ! -e portable/inside.zip ]]
rm jump
PATH="$PWD/plain:$PATH" build_product portable
if LC_ALL=C diff -r -x .logger-build -x '*.zip' expanded portable >diff.log; then false; fi
grep -q 'Only in expanded: .sentinel' diff.log
[[ $(wc -l <diff.log) == 1 ]]
unzip -tq product.zip
unzip -q product.zip -d offline
# The legacy compatibility constant and procedures may stay in the API.
# Current installers must never request the privilege or manage namespaces.
if grep -Ein 'CREATE ANY CONTEXT|LOGGER_CONTEXT|Using Context|((create( or replace)?|drop) context)[[:space:]]|logger\.null_global_contexts' \
    offline/{create_user,logger_install,logger_no_op,uninstall_logger}.sql; then
  echo 'Obsolete context dependency in release SQL' >&2
  exit 1
fi
[[ $(tail -n 2 offline/logger_no_op.pkb) == $'end logger;\n/' ]]
for file in README.md CHANGELOG.md CONTRIBUTING.md LICENSE VERSION tests/README.md docs/assets/{banner,documentation,logo,mini}.svg; do
  cmp "$file" "offline/$file"
done
[[ $(find offline/tests -type f) == offline/tests/README.md ]]
"$repo/tests/check-release-docs.sh" offline
for missing in 'docs/missing.md' 'README.md#missing-section'; do
  printf '# Broken\n\n[broken](%s)\n' "$missing" >offline/probe.md
  if "$repo/tests/check-release-docs.sh" offline >links.log 2>&1; then false; fi
  grep -Fq "$missing" links.log
done
for bad in '# One\n\n# Two\n' 'No title\n' '# One\n\n```\ncode\n```\n'; do
  printf "$bad" >offline/probe.md
  if "$repo/tests/check-release-docs.sh" offline >style.log 2>&1; then false; fi
  grep -Eq 'titles|untagged' style.log
done
unzip -p product.zip logger_install.sql >installer.sql
# Inspect both assembled scripts. Count embedded dynamic package DDL too.
for script in logger_install.sql logger_no_op.sql; do
  unzip -p product.zip "$script" | awk -v noop="$([[ $script == logger_no_op.sql ]] && echo 1)" '
    /create or replace package logger$/ { specs++; spec = NR }
    /create or replace package logger_buffer$/ { buffer = NR }
    /package body logger$/ { bodies++; body = NR }
    /create or replace trigger biu_logger_prefs/ { prefs = NR }
    /create or replace trigger biu_logger_apex_items/ { apex = NR }
    /create or replace view logger_logs_terse/ { terse = NR }
    END {
      if (specs != 1 || bodies != 1 || spec >= body ||
          (noop ? buffer : !buffer || buffer >= body) ||
          prefs <= body || apex <= body || terse <= body) exit 1
    }
  ' || { echo "Invalid package dependency order in $script"; exit 1; }
done
grep -Fq "$TEST_VERSION" installer.sql
unzip -p product.zip scripts/cleanup_logger_contexts.sql | cmp - source/scripts/cleanup_logger_contexts.sql
if grep -Eiq 'cleanup_logger_contexts' offline/{create_user,logger_install,logger_no_op,uninstall_logger}.sql; then
  echo 'DBA cleanup must remain opt-in'
  exit 1
fi
unzip -p product.zip scripts/migrate_logger_logs_utc.sql | cmp - source/scripts/migrate_logger_logs_utc.sql
if grep -Eiq 'migrate_logger_logs_utc|UTC_HELPER_ADDED|UTC_BACKFILLED|UTC_RENAMED' installer.sql; then
  echo 'Installer still contains automatic UTC migration'
  exit 1
fi
sha256sum product.zip >product.zip.sha256
: >"$TRACE"
if PREFLIGHT_RC=1 tests/run-tests.sh --connect /@test --release-zip product.zip >occupied.log 2>&1; then false; fi
if grep -q '/extracted/logger_install.sql' "$TRACE"; then false; fi
tests/run-tests.sh --connect /@test --release-zip product.zip >selected.log
grep -Fxq 'SQL client: SQLcl 26.3.2.0' selected.log
if grep -q 'gen_no_op.sql' "$TRACE"; then false; fi
grep -Fq '/extracted/logger_install.sql' "$TRACE"
tests/run-tests.sh --connect /@test >suite.log
grep -Fxq 'SQL client: SQLcl 26.3.2.0' suite.log
grep -Fq '/extracted/logger_install.sql' "$TRACE"
grep -Fq '/sql/logger/test_session.sql' "$TRACE"
grep -Fq '/sql/logger/test_cleanup.sql' "$TRACE"
grep -Fq '/sql/logger/test_status.sql' "$TRACE"
grep -Fq '/sql/logger/test_required_prefs.sql' "$TRACE"
grep -Fq '/sql/logger/test_failure_isolation.sql' "$TRACE"
grep -Fq '/sql/logger/test_buffer.sql' "$TRACE"
grep -Fq '/sql/logger/test_buffer_failure.sql' "$TRACE"
grep -Fq '/sql/logger/test_error_history.sql' "$TRACE"
grep -Fq '/sql/logger/test_buffer_sequence.sql' "$TRACE"
grep -Fq '/sql/logger/test_scope_levels.sql' "$TRACE"
grep -Fq '/logger_runtime_test.sql' "$TRACE"
grep -Fq '/logger_noop_test.sql' "$TRACE"
grep -Fq '/logger_debug_test.sql' "$TRACE"
grep -Fq '/extracted/uninstall_logger.sql' "$TRACE"
# Admin scenario. No fixture or external database is available in this copy.
cat >test.manifest <<'MANIFEST'
PREFIX=MOCK
EFFECTIVE_ADMIN_CONNECT=/@test
LOCATOR=test
DATA_TABLESPACE=USERS
TEMP_TABLESPACE=TEMP
for name in BUILD A B A_DEMO A_DEMO_OLD B_DEMO; do
  printf -v "${name}_USER" %s ""
  printf -v "${name}_PWD" %s ""
done
MANIFEST
. tests/lib/artifact.sh
prepare_release product.zip "$TEST_VERSION" "$root/snapshot"
tests/run-tests-against-db.sh --manifest "$root/test.manifest" --version "$TEST_VERSION" \
  --scenario B --prepared-artifact "$root/snapshot" >selected-admin.log
grep -Fxq 'SQL client: SQLcl 26.3.2.0' selected-admin.log
grep -Fq "$root/snapshot/extracted/logger_install.sql" "$TRACE"
: >"$TRACE"
SMOKE_VERSION="$TEST_VERSION   " tests/run-tests-against-db.sh --manifest "$root/test.manifest" \
  --version "$TEST_VERSION" --scenario NC >nc.log
grep -Fq 'B: fresh install: debug tests' nc.log
grep -Fq "/sql/logger/check_restricted_owner.sql" "$TRACE"
grep -Fq '/sql/logger/test_retention_sign.sql' "$TRACE"
# Verify the real runner records each failure exactly once and reaches cleanup.
expect_failure() {
  local key=$1 pattern=$2
  shift 2
  mkdir "$key"
  export TRACE="$root/$key/trace"
  if FAIL_ONCE="$pattern" tests/run-tests-against-db.sh --version "$TEST_VERSION" \
      --results-file "$root/$key/results" "$@" >"$key/output" 2>&1; then
    echo "Unexpected success for $key"
    exit 1
  fi
  test -e "$TRACE.failed"
  grep -qx 'FAIL_COUNT=1' "$key/results"
}
fresh=(--manifest "$root/test.manifest" --scenario B)
# The installed version must match exactly, including literal dots.
for reported in "$TEST_VERSION-rc.1" "${TEST_VERSION//./x}"; do
  if SMOKE_VERSION="$reported" tests/run-tests-against-db.sh --version "$TEST_VERSION" \
      "${fresh[@]}" --prepared-artifact "$root/snapshot" >version.log 2>&1; then
    echo "Unexpected acceptance of $reported"
    exit 1
  fi
  grep -Fq "version mismatch (expected $TEST_VERSION)" version.log
done
expect_failure regression '/logger_regression_test.sql' "${fresh[@]}"
grep -Fq 'regression tests failed (exit 42)' regression/output
[[ $(grep -c '/cleanup_regression.sql' "$TRACE") == 1 ]]
expect_failure restricted '/check_restricted_owner.sql' "${fresh[@]}"
if grep -Eq "/$TEST_VERSION/logger_install.sql|create_consumer_user.sql" "$TRACE"; then false; fi
expect_failure users 'create_consumer_user.sql' "${fresh[@]}"
expect_failure synonyms 'create_logger_synonyms.sql' "${fresh[@]}"
[[ $(grep -c 'create_logger_synonyms.sql' "$TRACE") == 1 ]]
expect_failure stack "SELECT 'UNIT_NAME=" "${fresh[@]}"
[[ $(grep -c '/sql/logger/test_writer.sql' "$TRACE") == 1 ]]
if grep -q 'GRANT UPDATE ON logger_prefs' "$TRACE"; then false; fi
grep -Fq 'grant_logger_reader.sql' "$TRACE"
grep -Fq 'DROP PROCEDURE logger_stack_probe' "$TRACE"
expect_failure debug '/compile_logger.sql" "APEX:TRUE,LOGGER_DEBUG:TRUE,LOGGER_PLUGIN_ERROR:TRUE"' "${fresh[@]}"
grep -Fq '/compile_logger.sql" "APEX:TRUE,LOGGER_DEBUG:FALSE,LOGGER_PLUGIN_ERROR:TRUE"' "$TRACE"
if grep -q 'logger_debug_test.sql' "$TRACE"; then false; fi
grep -Fq "/$TEST_VERSION/uninstall_logger.sql" "$TRACE"
expect_failure install '/extracted/logger_install.sql' --connect /@test
if grep -q 'logger_test.sql' "$TRACE"; then false; fi
export TRACE="$root/trace"
args=(--connect /@test --users 2 --iterations 10 --buckets 1 --warmup-iterations 1)
: >"$TRACE"
if PREFLIGHT_RC=1 tests/run-performance-tests.sh "${args[@]}" --release-zip product.zip \
    --output-dir "$root/occupied" >occupied-perf.log 2>&1; then
  echo 'Performance runner accepted an occupied schema' >&2
  exit 1
fi
if grep -q '/extracted/logger_install.sql' "$TRACE"; then false; fi
tests/run-performance-tests.sh "${args[@]}" --release-zip product.zip --output-dir "$root/selected" >selected-perf.log
if grep -q 'gen_no_op.sql' "$TRACE"; then false; fi
grep -Fq '/extracted/logger_install.sql' "$TRACE"
tests/run-performance-tests.sh "${args[@]}" --output-dir "$root/good" >perf.log
grep -Fxq 'SQL client: SQLcl 26.3.2.0' perf.log
grep -Fq '14 passed, 0 failed' perf.log
if DEBUG_ROWS=0 tests/run-performance-tests.sh "${args[@]}" --output-dir "$root/bad" >bad.log; then
  echo 'Missing log rows did not fail performance checks'
  exit 1
fi
grep -Fq 'logged 0 rows, expected 20' bad.log
if FAIL_ONCE='COUNT(1) cnt FROM logger_logs' tests/run-performance-tests.sh "${args[@]}" --output-dir "$root/query" >query.log 2>&1; then false; fi
grep -Fq 'row count query failed' query.log
grep -Fq '1 failed' query.log
# Simulate OMF and SYSDBA. Even then, performance must never reset an
# integration environment with the same normalized prefix.
args=(--admin-connect /@test --prefix same --users 2 --iterations 10 --buckets 1
      --warmup-iterations 1 --output-dir "$root/admin")
: >"$TRACE"
if COLLISIONS=1 tests/run-performance-tests.sh "${args[@]}" >collision.log; then false; fi
if grep -q '^@' "$TRACE"; then false; fi
if CREATE_RC=1 tests/run-performance-tests.sh "${args[@]}" >partial.log; then false; fi
grep -q 'drop_user.sql" "SAME_PCUR"' "$TRACE"
# A failed grant leaves our consumer behind. A name conflict means it is not ours.
grep -q 'drop_user.sql" "SAME_PCUR_U01"' "$TRACE"
: >"$TRACE"
if TAKEN_USER=SAME_PCUR_U01 tests/run-performance-tests.sh "${args[@]}" >taken.log; then false; fi
grep -q 'drop_user.sql" "SAME_PCUR"' "$TRACE"
if grep -q 'drop_user.sql" "SAME_PCUR_U' "$TRACE"; then false; fi
# A build-only failure removes the administrator and the build user, no tablespace.
rm -f "$TRACE.failed"
: >"$TRACE"
if FAIL_ONCE='create_user.sql" "SAME_PBUILD"' tests/run-performance-tests.sh "${args[@]}" >partial.log 2>&1; then false; fi
grep -Eq 'cleanup_test_env.sql" "[^"]*" "[^"]*" "SHARED" "SAME_PADMIN" "SAME_PBUILD" "-"' "$TRACE"
rm -f "$TRACE.failed"
: >"$TRACE"
if DROP_RC=1 tests/run-performance-tests.sh "${args[@]}" >cleanup.log; then false; fi
grep -q '14 passed, 0 failed' cleanup.log
grep -q 'Performance cleanup failed' cleanup.log
manifest=admin/environment/test-env.manifest
[[ -f $manifest ]]
if grep -Eq '^(A_|B_|NC_)' "$manifest"; then false; fi
if grep -Eq 'cleanup_test_env.sql|create_test_tablespaces.sql|"(SAME_(ADMIN|BUILD|NC|DEMO|CTX))' "$TRACE"; then false; fi
: >"$TRACE"
cleanup=(tests/cleanup-test-env.sh --admin-connect /@test --prefix SAME --output-dir admin/environment)
"${cleanup[@]}" >retry.log
[[ ! -e $manifest ]]
if "${cleanup[@]}" 2>/dev/null; then false; fi
[[ $(grep -c 'drop_user.sql' "$TRACE") == 5 ]]
for name in PADMIN PBUILD PCUR PCUR_U01 PCUR_U02; do
  grep -Fq "drop_user.sql\" \"SAME_$name\"" "$TRACE"
done
# Reuse the mock SYSDBA path for the two-owner environment and legacy cleanup.
: >"$TRACE"
env_args=(--admin-connect /@test --prefix SAME --output-dir admin/environment)
# Existing accounts or tablespaces stop before any DDL, whoever owns them.
for clash in COLLISIONS SPACE_COLLISIONS; do
  if env "$clash=1" tests/provision-test-env.sh "${env_args[@]}" >clash.log 2>&1; then false; fi
  grep -Fq 'already exist' clash.log
done
if grep -q '^@' "$TRACE" || [[ -e $manifest ]]; then false; fi
# A later failure removes only what this run created.
rm -f "$TRACE.failed"
if FAIL_ONCE='REVOKE CREATE JOB' tests/provision-test-env.sh "${env_args[@]}" >partial.log 2>&1; then false; fi
grep -Fq 'cleanup_test_env.sql" "SAME_DATA" "SAME_TEMP" "PREFIXED" "SAME_ADMIN" "SAME_BUILD"' "$TRACE"
[[ ! -e $manifest ]]
rm -f "$TRACE.failed"
: >"$TRACE"
# An account created by someone else after the check is never dropped.
if TAKEN_USER=SAME_BUILD tests/provision-test-env.sh "${env_args[@]}" >race.log 2>&1; then false; fi
grep -Fq '"PREFIXED" "SAME_ADMIN" "-" "-" "-" "-" "-" "-" "-" "-"' "$TRACE"
: >"$TRACE"
tests/provision-test-env.sh "${env_args[@]}" >provision.log
if grep -Eq 'cleanup_test_env.sql|drop_user.sql' "$TRACE"; then false; fi
grep -Fq 'REVOKE CREATE JOB FROM SAME_CTX_OWNER' "$TRACE"
if grep -q '^NC_' "$manifest"; then false; fi
cp "$manifest" legacy.manifest
: >"$TRACE"
"${cleanup[@]}" >cleanup.log
grep -Fq '"-" "SAME_DEMO_A" "SAME_DMOOLD_A" "SAME_DEMO_B" "-"' "$TRACE"
sed -e 's/^B_DEMO/NC_DEMO/' -e 's/DEMO_B/DEMO_NC/g' legacy.manifest >"$manifest"
printf '%s\n' NC_USER=SAME_NC NC_DEMO_OLD_USER=SAME_DMOOLD_NC >>"$manifest"
: >"$TRACE"
"${cleanup[@]}" >legacy-cleanup.log
grep -Fq '"SAME_NC" "SAME_DEMO_A" "SAME_DMOOLD_A" "SAME_DEMO_NC" "SAME_DMOOLD_NC"' "$TRACE"
# Without SYSDBA no administrator is created. The supplied login stays out of the manifest.
ISDBA=FALSE tests/provision-test-env.sh --admin-connect SAME_BOSS/hidden@test --prefix SAME \
  --output-dir admin/environment >plain.log
if grep -q hidden "$manifest"; then false; fi
"${cleanup[@]}" >plain-cleanup.log
echo 'Schema and performance runner contract tests passed'

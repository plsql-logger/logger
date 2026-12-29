#!/usr/bin/env bash
# Focused DDL recovery test. Requires a disposable empty owner with 3.1.1 privileges.
set -euo pipefail
: "${JOB_CONNECT:?Set JOB_CONNECT to an empty schema with CREATE JOB and CREATE ANY CONTEXT}"
repo=$(cd "$(dirname "$0")/.." && pwd)
. "$repo/tests/lib/oracle_cli.sh"
SQL_CLI=$(oracle_sql_cmd)
. "$repo/tests/lib/legacy_311.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
prepare_311 install_311.sql
LOGGER_CONNECT="$JOB_CONNECT" "$repo/build/build.sh" --output-zip product.zip
unzip -q product.zip
cp "$repo/tests/sql/logger/check_pref_install.sql" check.sql
# Stop at the actual package boundary. The original source must still be there.
grep -q '^PROMPT packages/logger.pks ' logger_install.sql
sed '/^PROMPT packages\/logger.pks /,$d' logger_install.sql >before_package.sql
sql_client "$JOB_CONNECT" <<'SQL' 2>&1 | check_311_log | tee probe.log
whenever oserror exit failure
whenever sqlerror exit failure
@logger_no_op.sql
@check.sql
@uninstall_logger.sql
alter session set plsql_ccflags='logger_no_op_install:false';
@logger_install.sql
@check.sql
@uninstall_logger.sql
@install_311.sql
whenever sqlerror exit failure
create table prior_logger_source as
  select type, line, text from user_source where name = 'LOGGER';
@before_package.sql
declare
  n number;
begin
  select count(*) into n from (
    select type, line, text from prior_logger_source
    minus
    select type, line, text from user_source where name = 'LOGGER'
  );
  if n <> 0 then raise_application_error(-20003, 'Legacy LOGGER replaced during table migration'); end if;
  select count(*) into n from prior_logger_source where type = 'PACKAGE BODY';
  if n = 0 then raise_application_error(-20004, 'Legacy package body missing'); end if;
end;
/
drop table prior_logger_source purge;
@logger_install.sql
@check.sql
-- The completed 3.1.1 fixture already has a composite key. Exercise
-- the older single-column state separately, then the gap after DROP.
alter table logger_prefs drop constraint logger_prefs_pk;
alter table logger_prefs add constraint logger_prefs_pk primary key (pref_name);
@logger_install.sql
@check.sql
alter table logger_prefs drop constraint logger_prefs_pk;
@logger_install.sql
@check.sql
begin
  logger.set_pref('CUSTOM', 'LEVEL', 'kept');
  commit;
end;
/
@logger_install.sql
@check.sql
declare
  n number;
begin
  select count(*) into n from logger_prefs where pref_type = 'CUSTOM'
    and pref_name = 'LEVEL' and pref_value = 'kept';
  if n <> 1 then raise_application_error(-20005, 'Lost custom preference'); end if;
  begin
    update logger_prefs set pref_value = 'changed' where pref_type = 'CUSTOM' and pref_name = 'LEVEL';
    raise_application_error(-20006, 'Direct preference update succeeded');
  exception when others then
    if sqlcode <> -20001 then raise; end if;
  end;
end;
/
@uninstall_logger.sql
prompt Preference migration checks passed
exit
SQL
grep -q '^Preference migration checks passed' probe.log

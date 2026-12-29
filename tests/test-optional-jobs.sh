#!/usr/bin/env bash
# Two disposable schemas. Build with only the base privileges, then use that
# same archive for both the restricted install and the 3.1.1 upgrade.
set -euo pipefail
: "${MIN_CONNECT:?Set MIN_CONNECT to an empty schema without job or context privileges}"
: "${JOB_CONNECT:?Set JOB_CONNECT to an empty schema with CREATE JOB and CREATE ANY CONTEXT}"
repo=$(cd "$(dirname "$0")/.." && pwd)
. "$repo/tests/lib/oracle_cli.sh"
SQL_CLI=$(oracle_sql_cmd)
. "$repo/tests/lib/legacy_311.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if (( $# == 0 )); then
  cd "$tmp"
  echo "Build probe with minimal privileges"
  LOGGER_CONNECT="$MIN_CONNECT" "$repo/build/build.sh" --output-zip product.zip
  sha256sum product.zip
  unzip -q product.zip
elif [[ $# == 2 && $1 == --prepared-artifact && -n $2 ]]; then
  . "$repo/tests/lib/artifact.sh"
  check_prepared_release "$2" "$(<"$repo/VERSION")"
  require_empty_schema "$MIN_CONNECT"
  # Keep the fixture and logs out of the shared installation directory.
  cp -R "$2/extracted/." "$tmp/"
  cd "$tmp"
else
  echo 'Expected no arguments or --prepared-artifact DIR' >&2
  exit 2
fi
prepare_311 install_311.sql
sql_client "$MIN_CONNECT" <<'SQL' | tee restricted.log
whenever oserror exit failure
whenever sqlerror exit failure
@logger_install.sql
@logger_install.sql
declare
  n number;
begin
  select count(*) into n from session_privs
   where privilege in ('CREATE JOB', 'CREATE ANY JOB', 'CREATE ANY CONTEXT');
  if n <> 0 then raise_application_error(-20001, 'Unexpected optional privileges'); end if;
  select count(*) into n from user_scheduler_jobs;
  if n <> 0 then raise_application_error(-20002, 'Unexpected jobs'); end if;
  logger.log_permanent('restricted install probe');
  select count(*) into n from logger_logs where text = 'restricted install probe';
  if n <> 1 then raise_application_error(-20003, 'Logging failed'); end if;
  logger.purge;
  logger.unset_client_level;
  logger.status('DBMS_OUTPUT');
end;
/
@uninstall_logger.sql
exit
SQL
if grep -Ei 'Using Context|missing privilege CREATE ANY CONTEXT' restricted.log; then
  echo 'Obsolete context diagnostic' >&2
  exit 1
fi
grep -Eq 'Log purge job[[:space:]]+: NOT INSTALLED' restricted.log
grep -Eq 'Client expiry job[[:space:]]+: NOT INSTALLED' restricted.log

sql_client "$JOB_CONNECT" <<'SQL' 2>&1 | check_311_log | tee upgrade.log
whenever oserror exit failure
whenever sqlerror exit failure
-- A brief lock may delay the uninstall. A lasting one still fails the test.
alter session set ddl_lock_timeout = 10;
declare
  n number;
begin
  select count(*) into n from user_objects;
  if n <> 0 or sys_context('USERENV','ISDBA') = 'TRUE' or sys_context('USERENV','CURRENT_SCHEMA') <> user then
    raise_application_error(-20004, 'Upgrade requires an empty, dedicated schema');
  end if;
end;
/
@install_311.sql
whenever sqlerror exit failure
begin
  dbms_scheduler.disable('LOGGER_UNSET_PREFS_BY_CLIENT', force => true);
  dbms_scheduler.set_attribute('LOGGER_PURGE_JOB', 'repeat_interval', 'FREQ=WEEKLY;BYDAY=MON');
end;
/
create table job_snapshot as
  select job_name, object_id, enabled, start_date, repeat_interval, job_action
    from user_scheduler_jobs join user_objects on object_name = job_name and object_type = 'JOB';
@logger_install.sql
@logger_install.sql
declare
  n number;
begin
  select count(*) into n from job_snapshot s join user_scheduler_jobs j on j.job_name = s.job_name
    join user_objects o on o.object_id = s.object_id and o.object_name = j.job_name
    where s.start_date = j.start_date and s.repeat_interval = j.repeat_interval and s.enabled = j.enabled and s.job_action = j.job_action;
  if n <> 2 then raise_application_error(-20005, 'Upgrade changed existing jobs'); end if;
end;
/
exec dbms_scheduler.drop_job('LOGGER_PURGE_JOB')
@logger_install.sql
declare
  n number;
begin
  select count(*) into n from user_scheduler_jobs
   where job_name = 'LOGGER_PURGE_JOB' and enabled = 'TRUE'
     and start_date > systimestamp and next_run_date >= start_date and run_count = 0;
  if n <> 1 then raise_application_error(-20010, 'Missing purge job recreated without delay'); end if;
end;
/
drop table job_snapshot purge;
@uninstall_logger.sql
declare
  n number;
begin
  select count(*) into n from user_scheduler_jobs;
  if n <> 0 then raise_application_error(-20006, 'Uninstall left jobs'); end if;
end;
/
variable before_install varchar2(30)
exec :before_install := to_char(sys_extract_utc(systimestamp), 'YYYYMMDDHH24MISSFF9')
@logger_install.sql
declare
  before_install timestamp := to_timestamp(:before_install, 'YYYYMMDDHH24MISSFF9');
  n number;
begin
  select count(*) into n from user_scheduler_jobs where enabled = 'TRUE' and
    ((job_name = 'LOGGER_PURGE_JOB' and repeat_interval = 'FREQ=DAILY; BYHOUR=1') or
     (job_name = 'LOGGER_UNSET_PREFS_BY_CLIENT' and repeat_interval = 'FREQ=HOURLY'));
  if n <> 2 then raise_application_error(-20007, 'Missing default schedules'); end if;
  select count(*) into n from user_scheduler_jobs
   where job_name = 'LOGGER_PURGE_JOB' and run_count = 0
     and sys_extract_utc(start_date) between before_install + interval '1' day
                                        and sys_extract_utc(systimestamp) + interval '1' day
     and next_run_date >= start_date
     and next_run_date < start_date + interval '1' day;
  if n <> 1 then raise_application_error(-20008, 'Expected 24 hours before the first daily purge'); end if;
  select count(*) into n from user_scheduler_jobs
   where job_name = 'LOGGER_UNSET_PREFS_BY_CLIENT' and start_date <= systimestamp;
  if n <> 1 then raise_application_error(-20009, 'Unexpected delay for client expiry'); end if;
end;
/
@uninstall_logger.sql
prompt Job checks complete
exit
SQL
grep -Eq 'Client expiry job[[:space:]]+: DISABLED' upgrade.log
grep -Eq 'Log purge job[[:space:]]+: ENABLED' upgrade.log
grep -q '^Job checks complete' upgrade.log
echo 'Optional job checks passed'

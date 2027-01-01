#!/usr/bin/env bash
# Explicitly opt in with a dedicated, empty, disposable CREATE JOB owner.
set -euo pipefail
: "${GUARD_CONNECT:?Set GUARD_CONNECT to an empty disposable owner}"
. "$(cd "$(dirname "$0")" && pwd)/lib/oracle_cli.sh"
cd "${1:?Pass the unpacked Logger build directory}"
for file in logger_install.sql logger_no_op.sql uninstall_logger.sql; do test -s "$file"; done
log=$(mktemp)
trap 'rm -f "$log"' EXIT

# Separate connections prove that the standalone scripts stop on error.
check() {
  local expected=$1 status=0
  sql_client "$GUARD_CONNECT" >"$log" 2>&1 <<SQL || status=$?
whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
set serveroutput on
set linesize 32767
$2
exit success rollback
SQL
  if [[ $expected == ok ]]; then
    if (( status != 0 )) || grep -Eq '(ORA|PLS|SP2)-[0-9]+|Error report -' "$log"; then
      tail -30 "$log"; exit 1
    fi
  # SQL*Plus can wrap an ORA message between words.
  elif (( status == 0 )) || ! grep -Fq "$expected" <<<"$(tr '\n' ' ' <"$log")"; then
    tail -30 "$log"; echo "Expected rejection: $expected"; exit 1
  fi
  echo "Passed: $expected"
}

check ok "declare n number;
begin
  select count(*) into n from user_objects;
  if n <> 0 or user in ('SYS','SYSTEM') or user <> sys_context('USERENV','CURRENT_SCHEMA') then
    raise_application_error(-20100,'Requires empty disposable owner');
  end if;
end;
/
create table guard_probe(id number);
create trigger biu_logger_prefs before insert on guard_probe begin null; end;
/"
for file in logger_install logger_no_op uninstall_logger; do
  check 'BIU_LOGGER_PREFS expected on LOGGER_PREFS' "whenever sqlerror continue
@$file.sql"
  check 'connect directly as the installation owner' "alter session set current_schema = system;
@$file.sql"
done
check 'ORA-20042' "drop trigger biu_logger_prefs;
create index logger_logs_idx1 on guard_probe(id);
@logger_install.sql"
check ok "drop index logger_logs_idx1;
drop table guard_probe purge;
@logger_install.sql
exec logger.set_pref('LOGGER','LOGGER_DEBUG','TRUE')
commit;"
# Check default and retained debug settings in fresh sessions.
check ok 'exec validate_logger'
# Add the constraint after backfilling existing rows. New inserts still
# omit the invisible column, reproducing the original ORA-01400.
check ok "alter table logger_logs add guard_required number invisible;
update logger_logs set guard_required = 1;
alter table logger_logs modify guard_required not null;
begin
  logger.log_error('must fail before repair');
  if nvl(logger.last_log_status,'?') <> 'INSERT_FAILED' or nvl(logger.last_log_error_code,0) <> -1400 then
    raise_application_error(-20100,'Expected missing mandatory value');
  end if;
end;
/"
for cmd in '@logger_install.sql' '@logger_no_op.sql' 'exec validate_logger'; do
  check 'LOGGER_LOGS.GUARD_REQUIRED is an extra NOT NULL column' "$cmd"
done
check 'LOGGER_LOGS.GUARD_REQUIRED is an extra NOT NULL column' "alter table logger_logs modify guard_required default (null);
exec validate_logger"
check 'LOGGER_LOGS.GUARD_EMPTY is an extra NOT NULL column' "alter table logger_logs modify guard_required default 42;
alter table logger_logs add guard_empty varchar2(10) default 'seed' not null;
alter table logger_logs modify guard_empty default '';
@logger_install.sql"
check ok "alter table logger_logs modify guard_empty default 'NULL';
alter table logger_logs add (
  guard_optional number,
  guard_identity number generated always as identity,
  guard_virtual number generated always as (id + 1) virtual not null);
exec validate_logger"
check ok "declare l_id number; n number;
begin
  l_id := logger.log_error('repaired insert');
  select count(*) into n from logger_logs where id=l_id and guard_required=42
    and guard_empty='NULL' and guard_identity is not null and guard_virtual=id+1 and guard_optional is null;
  if n <> 1 then raise_application_error(-20100,'Generated values missing'); end if;
end;
/
alter table logger_logs drop (guard_virtual,guard_identity,guard_optional,guard_empty,guard_required);"
for table in logger_logs_apex_items logger_prefs logger_prefs_by_client_id logger_scope_levels; do
  check "${table^^}.GUARD_REQUIRED is an extra NOT NULL column" "alter table $table add guard_required number default 1 not null;
alter table $table modify guard_required default null;
exec validate_logger"
  check ok "alter table $table drop column guard_required;"
done
check 'LOGGER_SCOPE_LEVELS.SCOPE exceeds 1000 bytes' "alter table logger_scope_levels modify (scope varchar2(1000 char));
exec validate_logger"
check ok "alter table logger_scope_levels modify (scope varchar2(1000 byte));
exec validate_logger"
echo 'Extra column checks passed'

for bad in -0,01 0 abc; do
  check 'invalid positive value for LOGGER.PURGE_AFTER_DAYS' "alter trigger biu_logger_prefs disable;
update logger_prefs set pref_value='$bad' where pref_type='LOGGER' and pref_name='PURGE_AFTER_DAYS';
commit;
alter trigger biu_logger_prefs enable;
@logger_no_op.sql"
  if [[ $bad == -0,01 ]]; then
    check 'invalid positive value for LOGGER.PURGE_AFTER_DAYS' '@logger_install.sql'
  fi
  check ok "declare n number;
begin
  select count(*) into n from logger_prefs, user_triggers
   where pref_type='LOGGER' and pref_name='PURGE_AFTER_DAYS' and pref_value='$bad'
     and trigger_name='BIU_LOGGER_PREFS' and status='ENABLED';
  if n <> 1 or logger.get_pref('LOGGER_VERSION') is null then
    raise_application_error(-20100,'Unexpected migration or package replacement');
  end if;
end;
/"
done

# Read the table directly while the no-op package deliberately returns NULL.
verify_prefs="declare n number;
begin
  select count(*) into n from logger_prefs where pref_type='LOGGER' and (
       (pref_name='PURGE_AFTER_DAYS' and pref_value='7')
    or (pref_name='PREF_BY_CLIENT_ID_EXPIRE_HOURS' and pref_value='1')
    or (pref_name='LEGACY_TEXT_PREF' and pref_value='7.50'));
  if n <> 3 then raise_application_error(-20100,'Unexpected legacy preferences'); end if;
end;
/"
check ok "alter trigger biu_logger_prefs disable;
update logger_prefs set pref_value='6,01' where pref_type='LOGGER' and pref_name='PURGE_AFTER_DAYS';
update logger_prefs set pref_value='.5' where pref_type='LOGGER' and pref_name='PREF_BY_CLIENT_ID_EXPIRE_HOURS';
insert into logger_prefs(pref_type,pref_name,pref_value) values ('LOGGER','LEGACY_TEXT_PREF','7.50');
commit;
alter trigger biu_logger_prefs enable;
@logger_no_op.sql
begin
  if logger.get_pref('LOGGER_VERSION') is not null then raise_application_error(-20100,'Expected no-op body'); end if;
  logger.set_pref('LOGGER','PURGE_AFTER_DAYS','42');
end;
/
$verify_prefs"
# The no-op body has already been preprocessed. The surviving repair
# procedure can still expose debug declarations in the specification.
check ok "exec validate_logger
begin
  logger.save_global_context('NOOP_PROBE','changed');
  if sys_context(logger.g_context_name,'NOOP_PROBE') is not null then
    raise_application_error(-20100,'No-op changed context');
  end if;
  if logger.log('no-op after debug recompile') is not null then
    raise_application_error(-20100,'No-op wrote a row');
  end if;
end;
/
$verify_prefs"
check ok "@logger_install.sql
begin
  if nvl(logger.get_pref('PURGE_AFTER_DAYS'),'?') <> '7' or logger.log('restored') is null then
    raise_application_error(-20100,'Restore failed');
  end if;
  logger.set_pref('LOGGER','LOGGER_DEBUG','FALSE');
  commit;
end;
/
$verify_prefs"
echo 'Regular to no-op to regular with legacy preferences passed'
check 'BIU_LOGGER_PREFS on LOGGER_PREFS is DISABLED' "alter trigger biu_logger_prefs disable;
exec validate_logger"
# In reverse order of the checks, so that each one is reached.
check 'BIU_LOGGER_APEX_ITEMS on LOGGER_LOGS_APEX_ITEMS is DISABLED' "alter trigger biu_logger_prefs enable;
alter trigger biu_logger_apex_items disable;
exec validate_logger"
check 'AIUD_LOGGER_SCOPE_LEVELS on LOGGER_SCOPE_LEVELS is DISABLED' "alter trigger biu_logger_apex_items enable;
alter trigger aiud_logger_scope_levels disable;
insert into logger_scope_levels(scope,logger_level) values ('guard.unnoticed','DEBUG');
commit;
exec validate_logger"
# Validation also picks up rules that were written past the trigger.
check ok "exec logger.set_level('ERROR')
alter trigger aiud_logger_scope_levels enable;
exec validate_logger
begin
  if not logger.ok_to_log('DEBUG','guard.unnoticed') then
    raise_application_error(-20100,'Rule not in effect after validation');
  end if;
end;
/
truncate table logger_scope_levels;
exec validate_logger
begin
  if logger.ok_to_log('DEBUG','guard.unnoticed') then
    raise_application_error(-20100,'Truncated rule in effect after validation');
  end if;
end;
/
exec logger.set_level('DEBUG')"
check 'objects still invalid after recompilation: TRIGGER AIUD_LOGGER_SCOPE_LEVELS' "create or replace trigger aiud_logger_scope_levels
  after insert or update or delete on logger_scope_levels
begin
  guard_no_such_procedure;
end;
/
exec validate_logger"
check 'missing trigger AIUD_LOGGER_SCOPE_LEVELS on LOGGER_SCOPE_LEVELS' "drop trigger aiud_logger_scope_levels;
exec validate_logger"
check 'missing trigger BIU_LOGGER_APEX_ITEMS on LOGGER_LOGS_APEX_ITEMS' "drop trigger biu_logger_apex_items;
exec validate_logger"
check 'missing trigger BIU_LOGGER_PREFS on LOGGER_PREFS' "drop trigger biu_logger_prefs;
exec validate_logger"
# Missing triggers never block the repair, a no-op installation or removal.
check ok "@logger_no_op.sql"
check ok "@logger_install.sql
exec validate_logger"
check 'Missing preference LOGGER.LOGGER_DEBUG' "alter trigger biu_logger_prefs enable;
delete from logger_prefs where pref_type='LOGGER' and pref_name='LOGGER_DEBUG';
commit;
exec validate_logger"
check ok "exec logger.set_pref('LOGGER','LOGGER_DEBUG','FALSE')
commit;"
check ok 'exec validate_logger'
check 'ORA-20042' "drop index logger_logs_idx1;
exec validate_logger;"
check 'ORA-20042' "create index logger_logs_idx1 on logger_logs(logger_level,time_stamp);
@logger_install.sql"
check ok "drop index logger_logs_idx1;
create index logger_logs_idx1 on logger_logs(time_stamp,logger_level,upper(scope));
@logger_install.sql
exec validate_logger;"
check 'objects still invalid after recompilation: TRIGGER BIU_LOGGER_APEX_ITEMS' "create or replace trigger biu_logger_apex_items
  before insert or update on logger_logs_apex_items for each row
begin
  guard_no_such_procedure;
end;
/
exec validate_logger"
check ok "alter table logger_logs add refxid number;
drop index logger_logs_ref_id_idx;
create index guard_refxid on logger_logs(refxid,scope);
@logger_install.sql
exec validate_logger
declare n number; begin
  select count(*) into n from user_ind_columns where table_name='LOGGER_LOGS' and column_name='REF_ID';
  if n <> 1 then raise_application_error(-20100,'REF_ID index missing'); end if;
end;
/
alter table logger_logs drop column refxid;"
check ok "drop index logger_logs_idx1;
create index guard_equivalent on logger_logs(time_stamp,logger_level);
exec dbms_scheduler.disable('LOGGER_PURGE_JOB')
@logger_install.sql
exec validate_logger;"
check 'unexpected Scheduler action' "begin
  if logger.get_pref('PURGE_AFTER_DAYS') <> '7' then raise_application_error(-20100,'Preference changed'); end if;
  dbms_scheduler.set_attribute('LOGGER_PURGE_JOB','job_action','begin null; end;');
end;
/
exec logger.status
@uninstall_logger.sql"
check 'dependent foreign key' "exec dbms_scheduler.set_attribute('LOGGER_PURGE_JOB','job_action','begin logger.purge; end; ')
create table guard_probe(id number references logger_logs(id));
@uninstall_logger.sql"
check 'unexpected primary key' "drop table guard_probe purge;
alter table logger_prefs disable constraint logger_prefs_pk;
@logger_install.sql"
check 'incompatible sequence' "alter table logger_prefs enable constraint logger_prefs_pk;
alter sequence logger_logs_seq cycle maxvalue 999999999;
@logger_install.sql"
# Exhaust a real noncycling sequence. No arbitrary minimum MAXVALUE.
check ok "alter sequence logger_logs_seq nocycle nomaxvalue nocache;
declare
  n number;
begin
  select logger_logs_seq.nextval into n from dual;
  execute immediate 'alter sequence logger_logs_seq maxvalue ' || to_char(n+1);
  select logger_logs_seq.nextval into n from dual;
  logger.log('sequence exhausted');
  if logger.last_log_id is not null or nvl(logger.last_log_status,'?') <> 'INSERT_FAILED'
     or nvl(logger.last_log_error_code,0) <> -8004 then
    raise_application_error(-20100,'Unexpected sequence exhaustion diagnostics');
  end if;
end;
/
alter sequence logger_logs_seq nomaxvalue;
begin
  if logger.log('sequence recovered') is null then raise_application_error(-20100,'Sequence recovery failed'); end if;
end;
/
@uninstall_logger.sql"

if has_partitioning "$GUARD_CONNECT"; then
# Owners who retire partitions had to remove the foreign key under 3.1.1 too.
check ok "@logger_install.sql
drop index logger_logs_ref_id_idx;
drop index logger_logs_idx1;
alter table logger_logs_apex_items drop constraint logger_logs_apx_itms_fk;
alter table logger_logs modify partition by range (time_stamp)
  interval (numtodsinterval(1,'DAY')) subpartition by hash (id) subpartitions 2
  (partition p0 values less than (timestamp '2020-01-01 00:00:00'));
alter table logger_logs drop constraint logger_logs_pk;
alter table logger_logs add constraint logger_logs_pk primary key (id, time_stamp) using index local;"
check ok "set serveroutput off
@logger_install.sql"
grep -q 'LOGGER_LOGS_APX_ITMS_FK is missing' "$log" || { echo 'Missing key was not reported'; exit 1; }
check ok "insert into logger_logs(id,logger_level,text,time_stamp) values (-1,16,'old',timestamp '2024-05-05 12:00:00');
commit;
alter table logger_logs drop partition for (timestamp '2024-05-05 12:00:00');
declare n number; begin
  select count(*) into n from user_indexes where table_name='LOGGER_LOGS' and status='UNUSABLE';
  if n > 0 or logger.log('after partition drop') is null then
    raise_application_error(-20100,'Partition drop broke logging');
  end if;
end;
/
exec validate_logger"
check ok '@logger_no_op.sql'
check ok '@logger_install.sql'
check 'invalid LOGGER_LOGS_APX_ITMS_FK' "alter table logger_logs_apex_items add constraint logger_logs_apx_itms_fk unique (log_id, id);
@logger_install.sql"
check ok "alter table logger_logs_apex_items drop constraint logger_logs_apx_itms_fk;
@uninstall_logger.sql"
echo 'Partitioned log table checks passed'
else
  echo 'Skipped: partitioned log tables, not available in this edition'
fi

# 3.1.1 treated these values as FALSE, 27.1.0 would treat them as TRUE.
check 'PROTECT_ADMIN_PROCS must be TRUE or FALSE, found false' "@logger_install.sql
alter trigger biu_logger_prefs disable;
update logger_prefs set pref_value='false' where pref_name='PROTECT_ADMIN_PROCS';
commit;
alter trigger biu_logger_prefs enable;
@logger_install.sql"
check 'PROTECT_ADMIN_PROCS must be TRUE or FALSE, found false' "alter session set nls_sort=binary_ci;
alter session set nls_comp=linguistic;
@logger_install.sql"
check 'INCLUDE_CALL_STACK must be TRUE or FALSE, found false' "exec logger.set_pref('LOGGER','PROTECT_ADMIN_PROCS','TRUE')
commit;
alter trigger biu_logger_prefs disable;
update logger_prefs set pref_value='false' where pref_name='INCLUDE_CALL_STACK';
commit;
alter trigger biu_logger_prefs enable;
@logger_install.sql"
check ok "exec logger.set_pref('LOGGER','INCLUDE_CALL_STACK','TRUE')
exec logger.set_pref('LOGGER','PROTECT_ADMIN_PROCS','TRUE')
@uninstall_logger.sql"

# A plugin name that only 3.1.1 could call must not fail silently later.
check ok '@logger_install.sql'
check 'PLUGIN_FN_ERROR needs an unquoted local procedure name' "alter trigger biu_logger_prefs disable;
update logger_prefs set pref_value='\"app\".\"Notify\"' where pref_name='PLUGIN_FN_ERROR';
commit;
alter trigger biu_logger_prefs enable;
@logger_install.sql"
check ok "exec logger.set_pref('LOGGER','PLUGIN_FN_ERROR','NONE')
@uninstall_logger.sql"

# Keep the total at 255 bytes. Check each segment, not the whole name.
check ok '@logger_install.sql'
check ok "exec logger.set_pref('LOGGER','PLUGIN_FN_ERROR',rpad('P',128,'P')||'.'||rpad('T',126,'T'))
commit;
exec validate_logger"
check '128 bytes per part' "alter trigger biu_logger_prefs disable;
update logger_prefs set pref_value=rpad('P',125,'P')||'.'||rpad('T',129,'T')
  where pref_type='LOGGER' and pref_name='PLUGIN_FN_ERROR';
commit;
alter trigger biu_logger_prefs enable;
exec validate_logger"
check ok '@logger_no_op.sql'
check '128 bytes per part' '@logger_install.sql'
check ok '@uninstall_logger.sql'

# Change one property at a time on an otherwise standard installation.
check ok "@logger_install.sql
exec dbms_scheduler.set_attribute('LOGGER_PURGE_JOB','job_action','begin null; logger.purge; end;')
@logger_install.sql
declare n number; begin
  select count(*) into n from user_scheduler_jobs
    where job_name='LOGGER_PURGE_JOB' and job_action='begin null; logger.purge; end;';
  if n <> 1 then raise_application_error(-20100,'Custom job action lost'); end if;
end;
/
exec dbms_scheduler.set_attribute('LOGGER_PURGE_JOB','job_action','begin logger.purge; end;')"
check ok "alter table logger_logs modify constraint logger_logs_lvl_ck disable;
alter table logger_logs enable novalidate constraint logger_logs_lvl_ck;
@logger_install.sql
declare n number; begin
  select count(*) into n from user_constraints where constraint_name='LOGGER_LOGS_LVL_CK'
    and status='ENABLED' and validated='NOT VALIDATED';
  if n <> 1 then raise_application_error(-20100,'Level check changed'); end if;
end;
/
alter table logger_logs modify constraint logger_logs_lvl_ck validate;"
check ok "alter table logger_logs_apex_items rename constraint logger_logs_apx_itms_fk to apx_log_fk;
@uninstall_logger.sql"
if grep -q 'LOGGER_LOGS_APX_ITMS_FK is missing' "$log"; then echo 'Renamed key was reported as missing'; exit 1; fi

# An application trigger can depend on Logger without belonging to Logger.
check ok "@logger_install.sql
create table guard_probe(id number);
create trigger logger_my_audit before insert on guard_probe begin logger.log('audit'); end;
/
insert into guard_probe values (1);
@uninstall_logger.sql
declare n number; begin
  select count(*) into n from user_triggers
    where trigger_name='LOGGER_MY_AUDIT' and table_name='GUARD_PROBE';
  if n <> 1 then raise_application_error(-20100,'Application trigger lost'); end if;
end;
/
drop table guard_probe purge;"

# Customizations that 3.1.1 tolerated.
check ok "@logger_install.sql
alter table logger_logs rename constraint logger_logs_pk to pk_ll;
alter table logger_logs modify constraint logger_logs_lvl_ck disable;
alter table logger_logs enable novalidate constraint logger_logs_lvl_ck;
alter table logger_logs_apex_items drop constraint logger_logs_apx_itms_fk;
alter table logger_logs_apex_items modify constraint logger_logs_apx_itms_pk disable;
alter table logger_logs_apex_items enable novalidate constraint logger_logs_apx_itms_pk;
alter table logger_logs_apex_items add constraint apx_log_fk
  foreign key (log_id) references logger_logs(id) on delete cascade;
create procedure guard_seq is n number; begin n := logger_logs_seq.nextval; end;
/
create trigger bi_logger_logs before insert on logger_logs for each row begin :new.action := 'custom'||logger_logs_seq.nextval; end;
/
alter trigger bi_logger_logs disable;
-- A scalable sequence starts each ID with instance and SID. A row from SID 999
-- is above the next ID of this session, although the sequence is intact.
alter sequence logger_logs_seq scale;
insert into logger_logs(id,logger_level,text,time_stamp)
  values (to_number('101999'||lpad('1',22,'0')),16,'high SID',timestamp '2024-05-05 12:00:00');
insert into logger_logs(id,logger_level,text,time_stamp) values (-1,16,'old',timestamp '2024-05-05 12:00:00');
commit;
exec dbms_scheduler.drop_job('LOGGER_PURGE_JOB')
exec dbms_scheduler.set_attribute('LOGGER_UNSET_PREFS_BY_CLIENT','job_action','begin '||lower(user)||'.logger.unset_client_level(); commit; end;')"
check ok "@logger_install.sql
exec validate_logger
declare n number; begin
  select count(*) into n from user_scheduler_jobs where job_name='LOGGER_PURGE_JOB' and enabled='TRUE';
  if n <> 1 then raise_application_error(-20100,'Missing job was not created'); end if;
  select count(*) into n from user_triggers where trigger_name='BI_LOGGER_LOGS';
  if n <> 1 then raise_application_error(-20100,'Custom trigger lost'); end if;
end;
/"
check ok "exec dbms_scheduler.set_attribute('LOGGER_PURGE_JOB','job_action','begin logger.purge(p_purge_min_level => ''TIMING''); end;')
@logger_install.sql"
check ok "exec dbms_scheduler.set_attribute('LOGGER_PURGE_JOB','job_action','begin null; logger.purge; end;')
@logger_install.sql
exec validate_logger
declare n number; begin
  select count(*) into n from user_scheduler_jobs
    where job_name='LOGGER_PURGE_JOB' and job_action='begin null; logger.purge; end;';
  if n <> 1 then raise_application_error(-20100,'Custom job action changed'); end if;
  select count(*) into n from user_constraints
    where constraint_name='LOGGER_LOGS_LVL_CK' and validated='NOT VALIDATED';
  if n <> 1 then raise_application_error(-20100,'Level check was rebuilt'); end if;
end;
/"
if grep -q 'LOGGER_LOGS_APX_ITMS_FK is missing' "$log"; then echo 'Renamed key was reported as missing'; exit 1; fi
# Replacing an old unvalidated rule could fail in the middle of the upgrade.
check 'unexpected definition of LOGGER_LOGS_LVL_CK' "alter table logger_logs drop constraint logger_logs_lvl_ck;
alter table logger_logs add constraint logger_logs_lvl_ck
  check (logger_level in (1,2,4,8,16,64,128)) enable novalidate;
@logger_install.sql"
check 'unexpected Scheduler action' "alter table logger_logs enable validate constraint logger_logs_lvl_ck;
@uninstall_logger.sql"
# A job for the Logger of another schema stays, and status reports it.
check 'CONFLICT - check LOGGER_PURGE_JOB' "exec dbms_scheduler.set_attribute('LOGGER_PURGE_JOB','job_action','begin other.logger.purge; end;')
exec logger.status('DBMS_OUTPUT')
exec raise_application_error(-20100,'show status')"
check 'unexpected Scheduler action' '@uninstall_logger.sql'
check 'external dependencies' "exec dbms_scheduler.set_attribute('LOGGER_PURGE_JOB','job_action','begin logger.purge; end;')
@uninstall_logger.sql"
check ok "drop procedure guard_seq;
drop trigger aiud_logger_scope_levels;
@uninstall_logger.sql"
echo 'Tolerated customizations passed'

-- Generates uninstall_logger.sql by querying LOGGER% objects in the current schema.
-- Runs at build time in a schema that contains only Logger's own objects, so
-- LOGGER% never matches user objects. The generated script drops fixed names.
-- Called from build.sh with two defines set beforehand:
--   define output_file = '/absolute/path/to/uninstall_logger.sql'
--   define version     = YY.N.patch

set feedback off
set heading off
set pagesize 0
set recsep off
set linesize 32767
set trimspool on
set echo off
set verify off
set sqlprompt ''
set termout off

spool &output_file

prompt -- Logger &version uninstall script. Run as the Logger schema owner.
prompt -- Existing legacy application contexts are left untouched.
prompt
-- The build owner and target owner may have different scheduler privileges.
-- Keep line-ending semicolons out of SQL*Plus input. PROMPT would strip them.
select 'begin' || chr(10) ||
       '  for j in (select job_name from user_scheduler_jobs' || chr(10) ||
       q'~             where job_name in ('LOGGER_PURGE_JOB', 'LOGGER_UNSET_PREFS_BY_CLIENT')) loop~' || chr(10) ||
       q'~    execute immediate 'begin dbms_scheduler.drop_job(:name, force => true); end;' using j.job_name;~' || chr(10) ||
       '  end loop;' || chr(10) ||
       'end;' || chr(10) || '/'
from dual;
prompt

select 'begin execute immediate ''drop view ' || object_name || '''; exception when others then if sqlcode != -942 then raise; end if; end;' || chr(10) || '/'
from user_objects
where object_type = 'VIEW'
  and object_name like 'LOGGER%'
order by object_name;

prompt

-- Dropping the spec drops the body too
select 'begin execute immediate ''drop package ' || object_name || '''; exception when others then if sqlcode != -4043 then raise; end if; end;' || chr(10) || '/'
from user_objects
where object_type = 'PACKAGE'
  and object_name like 'LOGGER%'
order by object_name;

prompt

select 'begin execute immediate ''drop procedure ' || object_name || '''; exception when others then if sqlcode != -4043 then raise; end if; end;' || chr(10) || '/'
from user_objects
where object_type = 'PROCEDURE'
  and (object_name like 'LOGGER%' or object_name = 'VALIDATE_LOGGER')
order by object_name;

prompt

-- Drop sequences before their tables. A table drop can fail with ORA-00054, and
-- the ownership check rejects a sequence without its table on the next run.
select 'begin execute immediate ''drop sequence ' || object_name || '''; exception when others then if sqlcode != -2289 then raise; end if; end;' || chr(10) || '/'
from user_objects
where object_type = 'SEQUENCE'
  and object_name like 'LOGGER%'
order by object_name;

prompt

-- The triggers go with their tables. Drop the child first. Never cascade into an application FK.
select 'begin execute immediate ''drop table ' || object_name || '''; exception when others then if sqlcode != -942 then raise; end if; end;' || chr(10) || '/'
from user_objects
where object_type = 'TABLE'
  and object_name like 'LOGGER%'
order by case when object_name = 'LOGGER_LOGS_APEX_ITEMS' then 0 else 1 end, object_name;

spool off

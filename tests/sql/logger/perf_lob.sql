-- SQL*Plus, disposable owner only. Commits rows and changes LOB storage settings.
whenever sqlerror exit failure rollback
whenever oserror exit failure rollback
set serveroutput on size unlimited
set linesize 300 feedback off verify off
alter session set nls_numeric_characters = '.,';
variable original_stack varchar2(5)
variable samples number
declare
  n number;
begin
  select count(*) into n from user_lobs
   where table_name = 'LOGGER_LOGS' and column_name = 'EXTRA'
     and securefile = 'YES' and in_row = 'YES' and cache = 'YES' and logging = 'YES';
  :samples := 0;
  :original_stack := logger.get_pref('INCLUDE_CALL_STACK');
  if n = 1 and user = sys_context('USERENV','CURRENT_SCHEMA')
     and sys_context('USERENV','CLIENT_IDENTIFIER') is null
     and logger.get_pref('LEVEL') = 'DEBUG' and :original_stack in ('TRUE','FALSE')
     and logger.get_pref('LOGGER_DEBUG') = 'FALSE' and logger.get_pref('PLUGIN_FN_ERROR') = 'NONE' then
    null;
  else
    raise_application_error(-20198, 'Use a fresh regular DEBUG owner with a cached logging SecureFile');
  end if;
  select count(*) into n from v$mystat join v$statname using (statistic#)
   where name in ('redo size','session logical reads','physical read total bytes',
                  'physical write total bytes','physical writes direct (lob)','user commits','redo synch writes');
  if n <> 7 then raise_application_error(-20198, 'Missing session statistics'); end if;
  logger.set_pref('LOGGER','INCLUDE_CALL_STACK','FALSE');
  commit;
end;
/
alter table logger_logs modify lob(extra) (nocache logging);
prompt LOB block round cache path chars calls us insert_us commit_us redo_B gets read_B write_B direct_lob syncs lob_blocks
@@perf_lob_block.sql 1 NO
exec dbms_session.reset_package
set serveroutput off
set serveroutput on size unlimited
alter table logger_logs modify lob(extra) (cache logging);
@@perf_lob_block.sql 2 YES
@@perf_lob_block.sql 3 YES
exec dbms_session.reset_package
set serveroutput off
set serveroutput on size unlimited
alter table logger_logs modify lob(extra) (nocache logging);
@@perf_lob_block.sql 4 NO
alter table logger_logs modify lob(extra) (cache logging);
exec logger.set_pref('LOGGER','INCLUDE_CALL_STACK',:original_stack)
commit;
begin
  if :samples <> 192 then raise_application_error(-20199, 'Incomplete run'); end if;
end;
/
prompt LOB checks passed

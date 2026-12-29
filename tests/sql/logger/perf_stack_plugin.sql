-- SQL*Plus, fresh disposable regular owner only. Leaves committed log rows.
whenever sqlerror exit failure rollback
whenever oserror exit failure rollback
set serveroutput on size unlimited
set feedback off verify off linesize 240
alter session set nls_numeric_characters = '.,';
variable original_stack varchar2(5)
begin
  :original_stack := logger.get_pref('INCLUDE_CALL_STACK');
  if logger.get_pref('LEVEL') = 'DEBUG' and logger.get_pref('PLUGIN_FN_ERROR') = 'NONE'
     and logger.get_pref('LOGGER_DEBUG') = 'FALSE' and :original_stack in ('TRUE','FALSE')
     and sys_context('USERENV','CLIENT_IDENTIFIER') is null then
    return;
  end if;
  raise_application_error(-20195, 'Use a fresh DEBUG owner without a plugin or client identifier');
end;
/
create package perf_callback_count as
  calls pls_integer := 0;
end;
/
create procedure perf_callback(p_rec in logger.rec_logger_log) is
begin
  if p_rec.id is not null then
    perf_callback_count.calls := perf_callback_count.calls + 1;
  end if;
end;
/

-- Set to 0 for NULL or 1024 for a smaller payload in a separate run.
define info_chars = 2048
prompt INFO payload characters = &info_chars
-- Balance first/last positions as the table grows. Recompile outside timing.
@@perf_stack_plugin_block.sql 1 NONE &info_chars
@@perf_stack_plugin_block.sql 2 PERF_CALLBACK &info_chars
@@perf_stack_plugin_block.sql 3 PERF_CALLBACK &info_chars
@@perf_stack_plugin_block.sql 4 NONE &info_chars

exec logger.set_pref('LOGGER','INCLUDE_CALL_STACK',:original_stack)
commit;
drop procedure perf_callback;
drop package perf_callback_count;
prompt Stack and plugin checks passed

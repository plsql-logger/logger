-- Dedicated test owner only. Replaces the LOGGER_BUFFER body and restores it.
set serveroutput on size unlimited
create or replace procedure test_buffer_plugin(p_rec in logger.rec_logger_log) as
  procedure rejected(p_call varchar2) is
  begin
    execute immediate 'begin logger.' || p_call || '; end;';
    raise_application_error(-20163, p_call || ' allowed in a plugin');
  exception when others then
    if sqlcode <> -20000 then raise; end if;
  end;
begin
  if p_rec.scope = 'test.buffer.plugin' then
    rejected('begin_buffer'); rejected('end_buffer'); rejected('reset_session');
    logger.log('from plugin');
    raise_application_error(-20164, 'plugin failure');
  end if;
end;
/
variable old_plugin varchar2(255)
variable old_level varchar2(20)
begin
  :old_plugin := logger.get_pref('PLUGIN_FN_ERROR');
  :old_level := logger.get_pref('LEVEL');
  logger.set_level('ERROR');
  logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'TEST_BUFFER_PLUGIN');
  commit;
end;
/
exec logger_configure
declare
  l_text clob;
begin
  logger.set_plugin_strict(true);
  logger.begin_buffer;
  begin
    logger.log_error('strict', 'test.buffer.plugin');
    raise_application_error(-20161, 'strict plugin did not raise');
  exception when others then
    if sqlcode <> -20164 then raise; end if;
  end;
  l_text := logger.buffer_snapshot;
  if dbms_lob.instr(l_text, 'strict') = 0 or dbms_lob.instr(l_text, 'from plugin') > 0
     or dbms_lob.instr(l_text, 'Entries: 1 ') = 0 then
    raise_application_error(-20161, 'strict plugin history: ' || dbms_lob.substr(l_text, 1000));
  end if;
  logger.reset_session;
end;
/
exec logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', :old_plugin)
commit;
exec logger_configure
drop procedure test_buffer_plugin;

-- A call keeps the packages it used until it ends. Replace the body in its own call.
variable body clob
variable stack varchar2(4000)
create or replace function test_buffer_error return number is
begin
  raise_application_error(-20165, 'application failure');
exception when others then
  return logger.log_error;
end;
/
declare
  l_body clob := 'create or replace ';
  l_id number;
begin
  for r in (select text from user_source where name = 'LOGGER_BUFFER' and type = 'PACKAGE BODY' order by line) loop
    l_body := l_body || r.text;
  end loop;
  :body := l_body;
  l_id := test_buffer_error;
  select call_stack into :stack from logger_logs where id = l_id;
  logger.begin_buffer;
  logger.log('lost');
end;
/
begin
  execute immediate 'create or replace package body logger_buffer as broken; end;';
exception when others then
  if sqlcode <> -24344 then raise; end if;
end;
/
variable failed varchar2(4000)
declare
  l_text clob;
  l_id number;
  l_count number;
  procedure verify(p_ok boolean, p_label varchar2) is
  begin
    if not nvl(p_ok, false) then
      raise_application_error(-20161, p_label || ' status=' || logger.last_log_status ||
        ' code=' || logger.last_log_error_code || ' ' || dbms_lob.substr(l_text, 500));
    end if;
  end;
begin
  -- Active buffer. The error row and its diagnosis must not change.
  l_id := test_buffer_error;
  select count(*) into l_count from logger_logs where id = l_id and error_code = -20165
    and text like '%application failure%'
    and regexp_replace(call_stack, 'line [0-9]+|0x[0-9a-f]+|[[:space:]]+[0-9]+') =
        regexp_replace(:stack, 'line [0-9]+|0x[0-9a-f]+|[[:space:]]+[0-9]+');
  verify(l_count = 1 and logger.last_log_status = 'STORED', 'error row with broken buffer');
  l_text := logger.buffer_snapshot;
  verify(l_text like 'Buffered log history unavailable: ORA-%', 'unavailable history');
  logger.reset_session;
  verify(logger.buffer_snapshot is null, 'reset with broken buffer');
  verify(test_buffer_error is not null, 'inactive with broken buffer');
  begin
    logger.begin_buffer;
    raise_application_error(-20161, 'start accepted a broken buffer');
  exception when others then
    if sqlcode not in (-4063, -4068, -6508) then raise; end if;
  end;
  verify(logger.buffer_snapshot is null, 'failed start');
exception when others then
  -- Restore the body below before reporting the failure.
  :failed := substr(sqlerrm, 1, 1900);
end;
/
begin
  execute immediate :body;
end;
/
-- One unhandled ORA-04068 can be necessary before the session recovers.
whenever sqlerror continue
begin logger.begin_buffer; end;
/
whenever sqlerror exit failure
set serveroutput on size unlimited
begin
  if :failed is not null then raise_application_error(-20161, :failed); end if;
  logger.begin_buffer;
  logger.log('recovered');
  if nvl(dbms_lob.instr(logger.buffer_snapshot, 'recovered'), 0) = 0 then
    raise_application_error(-20161, 'session did not recover');
  end if;
  logger.reset_session;
  logger.set_level(:old_level);
  dbms_output.put_line('Buffer failure checks passed');
end;
/
drop function test_buffer_error;

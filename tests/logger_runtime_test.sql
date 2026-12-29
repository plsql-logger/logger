-- Run in a dedicated test owner. The transaction probe explicitly rolls back.
set serveroutput on size unlimited
set feedback off
set verify off
@"&script_dir/lib/test_asserts_pkg.sql"

declare
  l_zone constant varchar2(128) := sessiontimezone;
  l_scope constant varchar2(64) := 'timer_' || lower(rawtohex(sys_guid()));
  l_seconds number;
  l_interval interval day to second;
  l_text logger_logs.text%type;

  procedure use_zone(p_zone varchar2) is
  begin
    execute immediate 'alter session set time_zone = ' || dbms_assert.enquote_literal(p_zone);
  end;
begin
  test_asserts.reset;
  test_asserts.section('timers across offset changes');
  logger.set_level(logger.g_debug);

  -- Simulate both directions of a DST transition without waiting for one.
  use_zone('+01:00');
  logger.time_start('seconds', false);
  logger.time_start('formatted', false);
  use_zone('+02:00');
  l_text := logger.time_stop('formatted', p_log_in_table => false);
  l_seconds := logger.time_stop_seconds('seconds', p_log_in_table => false);
  test_asserts.check_true('formatted duration excludes forward jump',
    regexp_like(l_text, '^00:0[0-4]:[0-5][0-9](\.[0-9]*[1-9])?$'), l_text);
  test_asserts.check_true('seconds exclude forward jump', l_seconds >= 0 and l_seconds < 300);

  declare
    l_function_scope varchar2(100) := l_scope || '_functions';
    l_rows number;
  begin
    logger.time_start('fn_text', false);
    logger.time_start('fn_seconds', false);
    logger.time_start('fn_interval', false);
    l_text := logger.time_stop('fn_text', l_function_scope);
    l_seconds := logger.time_stop_seconds('fn_seconds', l_function_scope);
    l_interval := logger.time_stop_ds_interval('fn_interval', l_function_scope);
    select count(*) into l_rows from logger_logs where scope = lower(l_function_scope)
      and logger_level = logger.g_timing and text is not null
      and unit_name in ('FN_TEXT', 'FN_SECONDS', 'FN_INTERVAL');
    test_asserts.check_true('timer functions store one entry each by default', l_rows = 3, 'found ' || l_rows);
    select count(*) into l_rows from logger_logs where scope = lower(l_function_scope)
      and unit_name = 'FN_TEXT' and text = l_text;
    test_asserts.check_true('timer function stores the returned text', l_rows = 1);
  end;

  logger.time_start('stop_row', false);
  logger.time_start('interval', false);
  use_zone('+01:00');
  l_interval := logger.time_stop_ds_interval('interval', p_log_in_table => false);
  logger.time_stop('stop_row', p_scope => l_scope);
  use_zone(l_zone);
  test_asserts.check_true('interval excludes backward jump',
    l_interval >= interval '0' second and l_interval < interval '5' minute);
  select text into l_text from logger_logs where scope = l_scope;
  test_asserts.check_true('procedure stores elapsed time without backward jump',
    regexp_like(l_text, '^STOP : stop_row - 00:0[0-4]:[0-5][0-9](\.[0-9]*[1-9])?$'), l_text);
  test_asserts.check_true('stopped timer consumed once',
    logger.time_stop_seconds('seconds', p_log_in_table => false) is null);
exception when others then
  use_zone(l_zone);
  raise;
end;
/

declare
  l_params logger.tab_param;
  l_id logger_logs.id%type;
  l_extra clob;
begin
  test_asserts.section('sparse parameters');
  logger.append_param(l_params, 'first', 'one');
  logger.append_param(l_params, 'removed', 'two');
  logger.append_param(l_params, 'third', 'three');
  l_params.delete(2);
  logger.append_param(l_params, 'fourth', 4);
  test_asserts.check_true('hole preserved and last entry intact',
    l_params.count = 3 and not l_params.exists(2) and l_params(3).val = 'three'
    and l_params.last = 4);
  l_id := logger.log('sparse parameters', p_params => l_params);
  select extra into l_extra from logger_logs where id = l_id;
  test_asserts.check_true('serialized in index order',
    dbms_lob.instr(l_extra, 'first: one' || chr(10) || 'third: three' || chr(10) || 'fourth: 4') > 0);
  l_params.delete;
  logger.append_param(l_params, 'again', 'one');
  test_asserts.check_true('empty array starts at one', l_params.first = 1);
end;
/

declare
  l_scope constant varchar2(64) := 'restart_' || lower(rawtohex(sys_guid()));
  l_seconds number;
  l_count pls_integer;
  l_start timestamp;
  l_elapsed interval day to second;
begin
  test_asserts.section('restart a named timer without increasing nesting');
  logger.time_reset;
  logger.time_start('repeat', false);
  dbms_session.sleep(0.1);
  l_start := sys_extract_utc(systimestamp);
  logger.time_start('repeat', p_scope => l_scope);
  l_seconds := logger.time_stop_seconds('repeat', p_log_in_table => false);
  l_elapsed := sys_extract_utc(systimestamp) - l_start;
  test_asserts.check_true('elapsed time starts at latest start',
    l_seconds >= 0 and numtodsinterval(l_seconds, 'SECOND') <= l_elapsed);
  test_asserts.check_true('one stop consumes both starts',
    logger.time_stop_seconds('repeat', p_log_in_table => false) is null);

  logger.time_start('outer', false);
  logger.time_start('inner', false);
  logger.time_start('inner', p_scope => l_scope);
  logger.time_stop('inner', p_scope => l_scope);
  logger.time_stop('outer', p_scope => l_scope);
  select count(*) into l_count from logger_logs where scope = l_scope
    and (text = '> START: inner' or text like '> STOP : inner - %' or text like 'STOP : outer - %');
  test_asserts.check_true('only distinct names add indentation', l_count = 3);

  logger.time_start('quiet', p_scope => l_scope, p_level => logger.g_timing);
  logger.time_start('quiet', p_scope => l_scope, p_level => logger.g_timing);
  logger.time_stop('quiet', p_scope => l_scope, p_level => logger.g_timing);
  logger.time_start('next', p_scope => l_scope);
  logger.time_stop('next', p_scope => l_scope);
  select count(*) into l_count from logger_logs where scope = l_scope
    and (text = 'START: repeat' or text = 'START: next' or text like 'STOP : next - %');
  test_asserts.check_true('restart and suppressed stop leave correct depth', l_count = 3);
  test_asserts.check_true('suppressed timer writes no rows', test_asserts.log_count(l_scope) = 6);
  logger.time_start('reset', false);
  logger.time_start('reset', false);
  logger.time_reset;
  test_asserts.check_true('reset clears restarted timer',
    logger.time_stop_seconds('reset', p_log_in_table => false) is null);
end;
/

declare
  l_log_id number;
  l_id number;
  l_after number;
begin
  test_asserts.section('APEX item row identity');
  l_log_id := logger.log('APEX item trigger test');
  insert into logger_logs_apex_items(log_id, app_session, item_name, item_value)
    values (l_log_id, 1, 'TEST_ITEM', 'original') returning id into l_id;
  update logger_logs_apex_items set item_value = 'updated' where id = l_id
    returning id into l_after;
  test_asserts.check_true('generated ID survives item update', l_id is not null and l_after = l_id);
  rollback;
end;
/

declare
  l_flags user_plsql_object_settings.plsql_ccflags%type;
  l_id logger_logs.id%type;
  l_level logger_logs.logger_level%type;
begin
  select upper(replace(plsql_ccflags, ' ', '')) into l_flags
    from user_plsql_object_settings where name = 'LOGGER' and type = 'PACKAGE BODY';
  if instr(l_flags, 'APEX:FALSE') > 0 then
    test_asserts.section('APEX diagnostics without APEX');
    logger.log_apex_items(p_level => logger.g_error);
    l_id := logger.last_log_id;
    select logger_level into l_level from logger_logs where id = l_id;
    test_asserts.check_true('explicit diagnostic level', l_level = logger.g_error);
    logger.log_apex_items;
    l_id := logger.last_log_id;
    select logger_level into l_level from logger_logs where id = l_id;
    test_asserts.check_true('default diagnostic level', l_level = logger.g_apex);
  end if;
end;
/

-- Keep all DDL outside the caller transaction. A regular table makes
-- an accidental commit observable even after ROLLBACK.
create table test_logger_caller (id number primary key);

declare
  l_scope constant varchar2(64) := 'tx_' || lower(rawtohex(sys_guid()));
  l_id logger_logs.id%type;
  l_failed_id logger_logs.id%type;
  l_count pls_integer;
begin
  test_asserts.section('caller transaction isolation');
  insert into test_logger_caller values (1);
  savepoint caller_work;
  l_id := logger.log('must survive rollback', l_scope);
  test_asserts.check_true('accepted log returns an ID', l_id is not null);
  -- Force a constraint failure in the autonomous insert.
  logger.ins_logger_logs(p_logger_level => -1, p_text => 'invalid',
                         p_scope => l_scope, po_id => l_failed_id);
  test_asserts.check_true('failed insert returns no ID', l_failed_id is null);
  select count(*) into l_count from test_logger_caller;
  test_asserts.check_true('caller work still pending after insert failure', l_count = 1);
  rollback to caller_work;
  rollback;
  select count(*) into l_count from test_logger_caller;
  test_asserts.check_true('Logger did not commit caller data', l_count = 0);
  select count(*) into l_count from logger_logs where scope = l_scope and id = l_id;
  test_asserts.check_true('accepted log survives caller rollback', l_count = 1);
  test_asserts.check_true('only the successful row persists', test_asserts.log_count(l_scope) = 1);
end;
/
drop table test_logger_caller purge;

begin
  dbms_output.put_line('Results: ' || test_asserts.pass_count || ' passed, ' || test_asserts.fail_count || ' failed.');
  if test_asserts.fail_count > 0 then
    raise_application_error(-20000, 'Runtime contract checks failed');
  end if;
end;
/

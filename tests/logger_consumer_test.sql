set serveroutput on size unlimited
set feedback off
set verify off

@"&script_dir/lib/test_asserts_pkg.sql"

declare

  function unique_scope return varchar2 is
  begin
    return 'test_' || to_char(systimestamp, 'HH24MISS.FF6') || '_' || lower(dbms_random.string('x', 6));
  end unique_scope;

  procedure setup is
  begin
    logger.clear_scope_filters;
    logger.time_reset;
    logger.clear_ref_id;
  end setup;

begin

  test_asserts.reset;
  setup;

  -- =========================================================================
  test_asserts.section('log_information — id, last_log_id, row, params, views');
  -- =========================================================================

  declare
    l_id     logger_logs.id%type;
    l_scope  varchar2(100) := unique_scope;
    l_row    logger_logs%rowtype;
    l_params logger.tab_param;
    l_count  pls_integer;
  begin
    logger.append_param(l_params, 'user_name', 'Alice');
    logger.append_param(l_params, 'action',    'login');
    l_id := logger.log_information('Consumer info test', l_scope, p_params => l_params);

    test_asserts.check_not_null('log_information returns id',           to_char(l_id));
    test_asserts.check_eq     ('last_log_id matches returned id',          to_char(logger.last_log_id), to_char(l_id));

    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_eq     ('log_information level',  l_row.logger_level, to_char(logger.g_information));
    test_asserts.check_eq     ('log_information text',   l_row.text,         'Consumer info test');
    test_asserts.check_eq     ('log_information scope',  l_row.scope,        l_scope);
    test_asserts.check_not_null('log_information extra has params',     l_row.extra);

    select count(1) into l_count from logger_logs_5_min  where id = l_id;
    test_asserts.check_true('log_information in logger_logs_5_min',  l_count = 1);
    select count(1) into l_count from logger_logs_60_min where id = l_id;
    test_asserts.check_true('log_information in logger_logs_60_min', l_count = 1);
    select count(1) into l_count from logger_logs_terse  where id = l_id;
    test_asserts.check_true('log_information in logger_logs_terse',  l_count = 1);
  end;

  -- =========================================================================
  test_asserts.section('log_error — id, level, extra, call_stack, views');
  -- =========================================================================

  declare
    l_id     logger_logs.id%type;
    l_scope  varchar2(100) := unique_scope;
    l_row    logger_logs%rowtype;
    l_params logger.tab_param;
    l_count  pls_integer;
  begin
    logger.append_param(l_params, 'error_code', -1403);
    l_id := logger.log_error('Consumer error test', l_scope, p_params => l_params);

    test_asserts.check_not_null('log_error returns id',           to_char(l_id));

    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_eq     ('log_error level',  l_row.logger_level, to_char(logger.g_error));
    test_asserts.check_eq     ('log_error text',   l_row.text,         'Consumer error test');
    test_asserts.check_not_null('log_error extra has params',     l_row.extra);
    test_asserts.check_not_null('log_error call_stack populated', l_row.call_stack);

    select count(1) into l_count from logger_logs_5_min  where id = l_id;
    test_asserts.check_true('log_error in logger_logs_5_min',  l_count = 1);
    select count(1) into l_count from logger_logs_60_min where id = l_id;
    test_asserts.check_true('log_error in logger_logs_60_min', l_count = 1);
  end;

  -- =========================================================================
  test_asserts.section('log_warning and log (debug)');
  -- =========================================================================

  declare
    l_scope varchar2(100) := unique_scope;
    l_row   logger_logs%rowtype;
  begin
    logger.log_warning('Consumer warning', l_scope);
    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_eq('log_warning level', l_row.logger_level, to_char(logger.g_warning));
  end;

  declare
    l_scope varchar2(100) := unique_scope;
    l_row   logger_logs%rowtype;
  begin
    logger.log('Consumer debug', l_scope);
    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_eq('log level', l_row.logger_level, to_char(logger.g_debug));
  end;

  -- =========================================================================
  test_asserts.section('ref_id — set_ref_id, clear_ref_id, per-call p_ref_id');
  -- =========================================================================

  declare
    l_scope varchar2(100) := unique_scope;
    l_row   logger_logs%rowtype;
  begin
    logger.set_ref_id('CONSUMER-REF-001');
    logger.log('ref_id test', l_scope);
    logger.clear_ref_id;
    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_eq('set_ref_id stored in ref_id column', l_row.ref_id, 'CONSUMER-REF-001');
  end;

  declare
    l_scope varchar2(100) := unique_scope;
    l_row   logger_logs%rowtype;
  begin
    logger.log('no ref_id', l_scope);
    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_null('clear_ref_id resets ref_id', l_row.ref_id);
  end;

  declare
    l_scope varchar2(100) := unique_scope;
    l_row   logger_logs%rowtype;
  begin
    logger.log('per-call ref_id', l_scope, p_ref_id => 'CALL-REF-001');
    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_eq('per-call p_ref_id stored', l_row.ref_id, 'CALL-REF-001');
  end;

  -- =========================================================================
  test_asserts.section('get_pref (read-only access)');
  -- =========================================================================

  declare
    l_level   varchar2(255);
    l_version varchar2(255);
  begin
    l_level   := logger.get_pref('LEVEL');
    l_version := logger.get_pref('LOGGER_VERSION');
    test_asserts.check_eq     ('get_pref LEVEL is DEBUG',        l_level,   'DEBUG');
    test_asserts.check_not_null('get_pref LOGGER_VERSION not null', l_version);
  end;

  -- =========================================================================
  test_asserts.section('can_update_logger_prefs');
  -- =========================================================================

  begin
    execute immediate 'begin if logger.can_update_logger_prefs then null; end if; end;';
    test_asserts.fail('consumer called trigger-only function');
  exception when others then
    test_asserts.check_true('trigger-only function rejects a consumer',
      instr(sqlerrm, 'PLS-00904') > 0, sqlerrm);
  end;

  -- =========================================================================
  test_asserts.section('ok_to_log — at debug level');
  -- =========================================================================

  -- g_timing (= g_debug * 2) exceeds the debug threshold → not logged
  test_asserts.check_true('ok_to_log true for g_permanent', logger.ok_to_log(logger.g_permanent));
  test_asserts.check_true('ok_to_log true for g_error',     logger.ok_to_log(logger.g_error));
  test_asserts.check_true('ok_to_log true for g_warning',   logger.ok_to_log(logger.g_warning));
  test_asserts.check_true('ok_to_log true for g_debug',     logger.ok_to_log(logger.g_debug));
  test_asserts.check_true('ok_to_log false for g_timing',   not logger.ok_to_log(logger.g_timing));

  -- =========================================================================
  test_asserts.section('append_param — number, date, varchar2');
  -- =========================================================================

  declare
    l_scope  varchar2(100) := unique_scope;
    l_params logger.tab_param;
    l_row    logger_logs%rowtype;
  begin
    logger.append_param(l_params, 'amount',   1234.56);
    logger.append_param(l_params, 'event_dt', sysdate);
    logger.append_param(l_params, 'label',    'test-run');
    logger.log_information('param types', l_scope, p_params => l_params);
    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_not_null('append_param number/date/varchar2 in extra', l_row.extra);
  end;

  -- =========================================================================
  test_asserts.section('timers');
  -- =========================================================================

  declare
    l_secs number;
  begin
    logger.time_start('consumer_secs', p_log_in_table => false, p_level => logger.g_debug);
    dbms_session.sleep(0.01);
    l_secs := logger.time_stop_seconds('consumer_secs', p_log_in_table => false, p_level => logger.g_debug);
    test_asserts.check_true('time_stop_seconds returns non-negative', l_secs >= 0);
  end;

  declare
    l_ds interval day to second;
  begin
    logger.time_start('consumer_ds', p_log_in_table => false, p_level => logger.g_debug);
    dbms_session.sleep(0.01);
    l_ds := logger.time_stop_ds_interval('consumer_ds', p_log_in_table => false, p_level => logger.g_debug);
    test_asserts.check_not_null('time_stop_ds_interval returns value',
      case when l_ds is null then null else 'non-null' end);
  end;

  -- =========================================================================
  -- Summary
  -- =========================================================================

  setup;
  dbms_output.put_line('');
  dbms_output.put_line('Results: ' || test_asserts.pass_count || ' passed, ' || test_asserts.fail_count || ' failed.');

  if test_asserts.fail_count > 0 then
    raise_application_error(-20000, test_asserts.fail_count || ' test(s) failed');
  end if;

end;
/

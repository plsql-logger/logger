set serveroutput on size unlimited
set feedback off
set verify off

@"&script_dir/lib/test_asserts_pkg.sql"

begin

  test_asserts.reset;

  -- =========================================================================
  test_asserts.section('no-op: ok_to_log always false');
  -- =========================================================================

  test_asserts.check_true('ok_to_log unknown name returns false', not logger.ok_to_log('DEUBG'));
  logger.purge('invalid', 'DEUBG');
  logger.purge(-1, -1);
  test_asserts.pass('no-op purge ignores invalid arguments');
  test_asserts.check_true('ok_to_log g_debug returns false',     not logger.ok_to_log(logger.g_debug));
  test_asserts.check_true('ok_to_log g_error returns false',     not logger.ok_to_log(logger.g_error));
  test_asserts.check_true('ok_to_log g_permanent returns false', not logger.ok_to_log(logger.g_permanent));

  -- =========================================================================
  test_asserts.section('no-op: log procedures write nothing and return null');
  -- =========================================================================

  declare
    l_scope  varchar2(100) := 'noop_' || lower(dbms_random.string('x', 8));
    l_id     logger_logs.id%type;
    l_count  pls_integer;
  begin
    logger.ins_logger_logs(logger.g_debug, 'ignored', l_scope, null, null, null, null, l_id);
    l_id := logger.log('should be ignored', l_scope);
    select count(1) into l_count from logger_logs where scope = l_scope;
    test_asserts.check_null('log function returns null id',  to_char(l_id));
    test_asserts.check_true('log writes no rows',            l_count = 0);
    test_asserts.check_null('last_log_id is null after log',    to_char(logger.last_log_id));
  end;

  declare
    l_scope varchar2(100) := 'noop_' || lower(dbms_random.string('x', 8));
    l_count pls_integer;
  begin
    logger.log_error('ignored', l_scope);
    test_asserts.check_true('no-op procedure leaves ID null without failure',
      logger.last_log_id is null and logger.last_log_status = 'SKIPPED' and logger.log_failure_count = 0);
    select count(1) into l_count from logger_logs where scope = l_scope;
    test_asserts.check_true('log_error writes no rows', l_count = 0);
  end;

  declare
    l_scope varchar2(100) := 'noop_' || lower(dbms_random.string('x', 8));
    l_count pls_integer;
  begin
    logger.log_permanent('ignored', l_scope);
    select count(1) into l_count from logger_logs where scope = l_scope;
    test_asserts.check_true('log_permanent writes no rows', l_count = 0);
  end;

  -- =========================================================================
  test_asserts.section('no-op: set_level raises exception');
  -- =========================================================================

  begin
    logger.set_level(logger.g_debug);
    test_asserts.fail('set_level did not raise in no-op');
  exception
    when others then
      test_asserts.check_true('set_level raises ORA-20000 in no-op', sqlcode = -20000, sqlerrm);
  end;

  -- =========================================================================
  test_asserts.section('no-op: timer functions return null');
  -- =========================================================================

  declare
    l_str  varchar2(50);
    l_secs number;
    l_ds   interval day to second;
  begin
    logger.time_start('noop_unit', false);
    l_str  := logger.time_stop('noop_unit',          p_log_in_table => false);
    test_asserts.check_null('time_stop returns null',              l_str);

    logger.time_start('noop_unit2');
    l_secs := logger.time_stop_seconds('noop_unit2', p_log_in_table => false);
    test_asserts.check_null('time_stop_seconds returns null',      to_char(l_secs));

    logger.time_start('noop_unit3');
    l_ds   := logger.time_stop_ds_interval('noop_unit3', p_log_in_table => false);
    test_asserts.check_null('time_stop_ds_interval returns null',
      case when l_ds is null then null else 'non-null' end);
  end;

  -- =========================================================================
  test_asserts.section('no-op: append_param does nothing');
  -- =========================================================================

  declare
    l_params logger.tab_param;
  begin
    logger.append_param(l_params, 'k', 'v');
    logger.append_param(l_params, 'n', 42);
    test_asserts.check_true('append_param does not add entries in no-op', l_params.count = 0);
  end;

  -- =========================================================================
  test_asserts.section('no-op: get_pref returns null');
  -- =========================================================================

  test_asserts.check_null('get_pref returns null in no-op',
    logger.get_pref('LOGGER_VERSION'));

  -- =========================================================================
  test_asserts.section('no-op: set_pref does nothing (no exception)');
  -- =========================================================================

  begin
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '7');
    test_asserts.pass('set_pref raises no exception in no-op');
  exception
    when others then
      test_asserts.fail('set_pref raised unexpected exception in no-op');
  end;

  -- =========================================================================
  test_asserts.section('no-op: version constants still accessible');
  -- =========================================================================

  test_asserts.check_true('g_logger_version_major > 0', logger.g_logger_version_major > 0);

  test_asserts.check_eq('sprintf still formats', logger.sprintf('a %s', 'b'), 'a b');
  test_asserts.check_eq('tochar still converts', logger.tochar(true), 'TRUE');

  test_asserts.check_null('date_text_format: explicit reference remains no-op',
    logger.date_text_format(date '2000-01-01', date '2000-01-02'));

  -- =========================================================================
  -- Summary
  -- =========================================================================

  dbms_output.put_line('');
  dbms_output.put_line('Results: ' || test_asserts.pass_count || ' passed, ' || test_asserts.fail_count || ' failed.');

  if test_asserts.fail_count > 0 then
    raise_application_error(-20000, test_asserts.fail_count || ' test(s) failed');
  end if;

end;
/

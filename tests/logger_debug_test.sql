set serveroutput on size unlimited
set feedback off
set verify off

@"&script_dir/lib/test_asserts_pkg.sql"

begin

  test_asserts.reset;
  test_asserts.section('debug: deprecated context API');
  savepoint before_legacy_calls;
  logger.save_global_context('LEGACY_DEBUG_PROBE', 'changed');
  test_asserts.check_true('deprecated save leaves the namespace untouched',
    sys_context(logger.g_context_name, 'LEGACY_DEBUG_PROBE') is null);
  logger.null_global_contexts;
  rollback to before_legacy_calls;

  test_asserts.section('debug: exact elapsed intervals');
  test_asserts.check_eq('negative fraction', logger.format_timer(interval '-0.125' second), '-00:00:00.125');
  test_asserts.check_eq('negative day', logger.format_timer(interval '-1 02:03:04.5' day to second), '-1 02:03:04.5');
  test_asserts.check_eq('zero', logger.format_timer(interval '0' second), '00:00:00');
  test_asserts.check_eq('whole second', logger.format_timer(interval '1' second), '00:00:01');
  test_asserts.check_eq('whole ten', logger.format_timer(interval '10' second), '00:00:10');
  test_asserts.check_eq('trim fraction', logger.format_timer(interval '10.120000' second), '00:00:10.12');
  test_asserts.check_eq('before midnight', logger.format_timer(interval '0 23:59:59.999999' day to second), '23:59:59.999999');
  test_asserts.check_eq('one day', logger.format_timer(interval '1' day), '1 00:00:00');
  test_asserts.check_eq('multiple days', logger.format_timer(interval '2 01:02:03.000001' day to second), '2 01:02:03.000001');

  -- =========================================================================
  test_asserts.section('debug: assert');
  -- =========================================================================

  begin
    logger.assert(1 = 1, 'should not raise');
    test_asserts.pass('assert: true condition does not raise');
  exception
    when others then
      test_asserts.fail('assert: true condition raised unexpectedly');
  end;

  begin
    logger.assert(1 = 2, 'expected failure');
    test_asserts.fail('assert: false condition did not raise');
  exception
    when others then
      test_asserts.check_eq('assert: false condition raises ORA-20000',
        to_char(sqlcode), to_char(-20000));
  end;

  begin
    logger.assert(null, 'null treated as false');
    test_asserts.fail('assert: null condition did not raise');
  exception
    when others then
      test_asserts.pass('assert: null condition raises exception');
  end;

  -- =========================================================================
  test_asserts.section('debug: get_level_number');
  -- =========================================================================

  logger.set_level(logger.g_debug);
  test_asserts.check_eq('get_level_number at g_debug',
    to_char(logger.get_level_number), to_char(logger.g_debug));

  logger.set_level(logger.g_warning);
  test_asserts.check_eq('get_level_number at g_warning',
    to_char(logger.get_level_number), to_char(logger.g_warning));

  logger.set_level(logger.g_error);
  test_asserts.check_eq('get_level_number at g_error',
    to_char(logger.get_level_number), to_char(logger.g_error));

  logger.set_level(logger.g_debug);

  -- =========================================================================
  test_asserts.section('debug: is_integer');
  -- =========================================================================

  test_asserts.check_true('is_integer: integer',         logger.is_integer('42'));
  test_asserts.check_true('is_integer: negative',        logger.is_integer('-7'));
  test_asserts.check_true('is_integer: zero',            logger.is_integer('0'));
  test_asserts.check_true('is_integer: false for text',  not logger.is_integer('abc'));
  test_asserts.check_true('is_integer: false for mixed', not logger.is_integer('12abc'));
  test_asserts.check_true('is_integer: false for decimal point', not logger.is_integer('1.5'));
  test_asserts.check_true('is_integer: false for decimal comma', not logger.is_integer('1,5'));
  test_asserts.check_true('is_integer: false for exponent',      not logger.is_integer('1e2'));
  test_asserts.check_true('is_integer: false for null',          not logger.is_integer(null));

  -- =========================================================================
  test_asserts.section('debug: normalize_unit_name');
  -- =========================================================================

  declare
    l_suffix constant varchar2(20) := '.TARGET_PROC';
    l_result logger_logs.unit_name%type;
  begin
    test_asserts.check_eq('normalize_unit_name: short name is unchanged',
      logger.normalize_unit_name('OWNER.PACKAGE.PROC'), 'OWNER.PACKAGE.PROC');

    l_result := logger.normalize_unit_name(rpad('OWNER.PACKAGE.', 320, 'X') || l_suffix);
    test_asserts.check_true('normalize_unit_name: ASCII result is 255 bytes', lengthb(l_result) = 255);
    test_asserts.check_eq('normalize_unit_name: ASCII result preserves subprogram',
      substr(l_result, -length(l_suffix)), l_suffix);

    l_result := logger.normalize_unit_name(rpad(unistr('\03A9'), 200, unistr('\03A9')) || l_suffix);
    test_asserts.check_true('normalize_unit_name: multibyte result fits 255 bytes', lengthb(l_result) <= 255);
    test_asserts.check_eq('normalize_unit_name: multibyte result preserves subprogram',
      substr(l_result, -length(l_suffix)), l_suffix);
  end;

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

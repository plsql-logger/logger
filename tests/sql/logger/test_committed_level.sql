-- Called by logger_regression_test.sql with TEST_ASSERTS already initialized.
exec test_asserts.section('committed global level changes invalidate both gate decisions')
declare
  procedure cleanup is
  begin
    rollback;
    execute immediate 'alter trigger biu_logger_prefs enable';
    logger.set_level(logger.g_debug);
  end;
begin
  dbms_session.clear_identifier;
  logger.clear_scope_filters;
  logger.set_level(logger.g_debug);
  -- Simulate maintenance outside the API, without trigger-based invalidation.
  execute immediate 'alter trigger biu_logger_prefs disable';
  test_asserts.check_true('TIMING suppressed before change', not logger.ok_to_log(logger.g_timing));
  update logger_prefs set pref_value = logger.g_timing_name
   where pref_type = 'LOGGER' and pref_name = 'LEVEL';
  commit;
  test_asserts.check_true('committed increase visible immediately', logger.ok_to_log(logger.g_timing));
  update logger_prefs set pref_value = logger.g_debug_name
   where pref_type = 'LOGGER' and pref_name = 'LEVEL';
  commit;
  test_asserts.check_true('committed decrease visible immediately', not logger.ok_to_log(logger.g_timing));
  execute immediate 'alter trigger biu_logger_prefs enable';
exception when others then
  -- Abort the suite if later tests cannot rely on trigger and level state.
@@cleanup_on_failure.sql
end;
/

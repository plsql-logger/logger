set serveroutput on size unlimited
set feedback off
set verify off

-- Permissions tests: run as a consumer user.
-- Both the fresh install and the 3.1.1 fixture default to PROTECT_ADMIN_PROCS=TRUE.
-- Tests that direct DML on logger tables is blocked and that admin procedures
-- raise an error when called from a non-owner schema.

@"&script_dir/lib/test_asserts_pkg.sql"

begin

  test_asserts.reset;

  -- =========================================================================
  test_asserts.section('direct DML on logger tables blocked');
  -- =========================================================================

  declare
    l_blocked boolean := false;
  begin
    begin
      execute immediate 'insert into logger_logs(id, logger_level, text, time_stamp) select 1, 1, ''x'', systimestamp from dual where 1 = 0';
    exception
      when others then l_blocked := true;
    end;
    if l_blocked then test_asserts.pass('INSERT into logger_logs blocked');
    else test_asserts.fail('INSERT into logger_logs should be blocked');
    end if;
  end;

  declare
    l_blocked boolean := false;
  begin
    begin
      execute immediate 'delete from logger_logs where 1 = 0';
    exception
      when others then l_blocked := true;
    end;
    if l_blocked then test_asserts.pass('DELETE from logger_logs blocked');
    else test_asserts.fail('DELETE from logger_logs should be blocked');
    end if;
  end;

  declare
    l_blocked boolean := false;
  begin
    begin
      execute immediate 'update logger_prefs set pref_value = pref_value where 1 = 0';
    exception
      when others then l_blocked := true;
    end;
    if l_blocked then test_asserts.pass('UPDATE on logger_prefs blocked');
    else test_asserts.fail('UPDATE on logger_prefs should be blocked');
    end if;
  end;

  -- =========================================================================
  test_asserts.section('admin procedures blocked (PROTECT_ADMIN_PROCS=TRUE)');
  -- =========================================================================

  begin
    logger.set_level(logger.g_debug);
    test_asserts.fail('set_level should be blocked by PROTECT_ADMIN_PROCS');
  exception
    when others then
      test_asserts.pass('set_level blocked (PROTECT_ADMIN_PROCS=TRUE)');
      test_asserts.check_true(
        'admin error explains schema-owner action',
        instr(sqlerrm, 'install schema owner') > 0
        and instr(sqlerrm, 'Run: exec logger.set_pref') = 0,
        'unexpected message: ' || sqlerrm);
  end;

  begin
    logger.purge_all;
    test_asserts.fail('purge_all should be blocked by PROTECT_ADMIN_PROCS');
  exception
    when others then
      test_asserts.pass('purge_all blocked (PROTECT_ADMIN_PROCS=TRUE)');
  end;

  begin
    logger.purge(p_purge_after_days => '7', p_purge_min_level => logger.g_debug_name);
    test_asserts.fail('purge should be blocked by PROTECT_ADMIN_PROCS');
  exception
    when others then
      test_asserts.check_true('purge blocked (PROTECT_ADMIN_PROCS=TRUE)',
        instr(sqlerrm, 'install schema owner') > 0, 'unexpected message: ' || sqlerrm);
  end;

  begin
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '99');
    test_asserts.fail('set_pref(LOGGER,...) should be blocked by PROTECT_ADMIN_PROCS');
  exception
    when others then
      test_asserts.pass('set_pref(LOGGER,...) blocked (PROTECT_ADMIN_PROCS=TRUE)');
  end;

  begin
    logger.set_pref('LOGGER', 'PROTECT_ADMIN_PROCS', 'FALSE');
    test_asserts.fail('set_pref(LOGGER,PROTECT_ADMIN_PROCS,...) should be blocked');
  exception
    when others then
      test_asserts.pass('set_pref cannot disable PROTECT_ADMIN_PROCS as consumer');
  end;

  -- =========================================================================
  test_asserts.section('consumers may set temporary client levels as in 3.1.1');
  declare
    l_global varchar2(20);
    procedure check_level(p_client varchar2, p_expected varchar2, p_name varchar2) is
    begin
      dbms_session.set_identifier(p_client);
      test_asserts.check_eq(p_name, logger.get_pref('LEVEL'), p_expected);
    end;
  begin
    dbms_session.clear_identifier;
    l_global := logger.get_pref('LEVEL');
    logger.set_level('WARNING', 'own');
    logger.set_level('OFF', 'other');
    check_level('own', 'WARNING', 'consumer sets a client level');
    check_level('other', 'OFF', 'consumer sets the level of another client');
    logger.unset_client_level('own');
    check_level('own', l_global, 'consumer removes a client level');
    logger.unset_client_level;
    check_level('other', 'OFF', 'cleanup keeps an active client level');
    logger.unset_client_level_all;
    check_level('other', l_global, 'consumer removes all client levels');
    dbms_session.clear_identifier;
  end;

  -- Summary
  -- =========================================================================

  dbms_output.put_line('');
  dbms_output.put_line('Results: ' || test_asserts.pass_count || ' passed, ' || test_asserts.fail_count || ' failed.');

  if test_asserts.fail_count > 0 then
    raise_application_error(-20000, test_asserts.fail_count || ' test(s) failed');
  end if;

end;
/

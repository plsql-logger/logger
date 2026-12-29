-- Dedicated regression owner only. Also called in a fresh session when
-- the test client exits early. Never recompile LOGGER during teardown.
whenever sqlerror exit failure rollback
whenever oserror exit failure rollback
declare
  plugin logger_prefs.pref_value%type;
  missing boolean := false;
  procedure discard(kind varchar2, name varchar2) is
  begin
    execute immediate 'drop ' || kind || ' ' || name ||
      case when kind = 'table' then ' purge' end;
  exception when others then
    if sqlcode <> (case when kind = 'table' then -942 else -4043 end) then raise; end if;
  end;
begin
  begin
    select pref_value into plugin from logger_prefs
     where pref_type = 'LOGGER' and pref_name = 'PLUGIN_FN_ERROR';
  exception when no_data_found then
    missing := true;
  end;
  if upper(plugin) in ('LOGGER_TEST_ERROR_PLUGIN', upper(user) || '.LOGGER_TEST_ERROR_PLUGIN') then
    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'NONE');
    commit;
  end if;
  -- Dropping the probe table also removes its FGA policy after an abort.
  discard('table', 'logger_fga_probe');
  discard('procedure', 'logger_fga_handler');
  discard('procedure', 'logger_deep_log_info');
  discard('procedure', 'logger_deep_recurse_for_oversized_error_backtrace');
  discard('procedure', 'logger_test_error_plugin');
  discard('package', 'LOGGER_UNIT_NAME_' || rpad('X', 108, 'X'));
  if missing then
    raise_application_error(-20181, 'Missing LOGGER.PLUGIN_FN_ERROR. Repair the test installation before running regressions.');
  end if;
end;
/

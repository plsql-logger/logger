-- Run as the owner of a no-op build. Administrative calls must not change data.
declare
  l_logs number;
  l_prefs number;
  l_clients number;
  l_scopes number;
begin
  insert into logger_logs(id, logger_level, text, time_stamp) values (-77, 16, 'no-op probe', systimestamp);
  insert into logger_prefs(pref_type, pref_name, pref_value) values ('NOOP_PROBE', 'KEEP', 'old');
  insert into logger_prefs_by_client_id(client_id, logger_level, include_call_stack, created_date, expiry_date)
    values ('noop-probe', 'DEBUG', 'FALSE', sysdate - 2, sysdate - 1);
  insert into logger_scope_levels(scope, logger_level) values ('noop.probe', 'DEBUG');
  commit; -- The calls below could use autonomous transactions.
  logger.set_pref('NOOP_PROBE', 'KEEP', 'new');
  logger.del_pref('NOOP_PROBE', 'KEEP');
  logger.unset_client_level;
  logger.unset_client_level('noop-probe');
  logger.unset_client_level_all;
  logger.unset_scope_level('noop.probe');
  logger.purge('0', 'DEBUG');
  logger.purge_all;
  select count(*) into l_logs from logger_logs where id = -77;
  select count(*) into l_prefs from logger_prefs where pref_type = 'NOOP_PROBE' and pref_value = 'old';
  select count(*) into l_clients from logger_prefs_by_client_id where client_id = 'noop-probe';
  select count(*) into l_scopes from logger_scope_levels where scope = 'noop.probe';
  delete from logger_scope_levels where scope = 'noop.probe';
  delete from logger_logs where id = -77;
  delete from logger_prefs where pref_type = 'NOOP_PROBE';
  delete from logger_prefs_by_client_id where client_id = 'noop-probe';
  commit;
  if l_logs <> 1 or l_prefs <> 1 or l_clients <> 1 or l_scopes <> 1 then
    raise_application_error(-20170, 'no-op call changed data: logs=' || l_logs || ' prefs=' || l_prefs || ' clients=' || l_clients || ' scopes=' || l_scopes);
  end if;
  dbms_output.put_line('No-op administration passed');
end;
/

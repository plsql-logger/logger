-- Test the import before a reinstall could repair missing objects.
exec validate_logger
declare
  n number;
  m number;
  last_id number;
  permanent_level constant number := logger.g_permanent;
  payload clob := rpad('x', 5000, 'x');
  procedure verify(ok boolean, message varchar2) is
  begin
    if ok then return; end if;
    raise_application_error(-20100, message);
  end;
begin
  select count(*) into n from user_objects where status <> 'VALID';
  verify(n = 0, 'Invalid imported objects');
  select count(*), max(id), count(case when dbms_lob.compare(extra, payload) = 0 then 1 end)
    into n, last_id, m from logger_logs where scope = 'dp.probe' and ref_id = 'DP-REF';
  verify(n = 501 and m = 500, 'Missing rows, reference IDs or CLOB data');
  verify(logger.get_pref('DP_PREF','CUST') = 'kept', 'Custom preference lost');
  dbms_session.set_identifier('dp-client');
  verify(logger.get_pref('LEVEL') = 'ERROR' and not logger.ok_to_log(logger.g_debug),
         'Client override lost');
  dbms_session.clear_identifier;
  verify(logger.ok_to_log('ERROR','dp.loud') and not logger.ok_to_log('ERROR','dp.quiet'), 'Scope rule lost');
  logger.log('suppressed', 'dp.history');
  logger.log_error('error', 'dp.history');
  select count(*) into n from logger_logs where scope = 'dp.history' and text = 'suppressed';
  verify(n = 1 and logger.get_pref('ERROR_HISTORY') = '5', 'Error history setting lost');
  select count(*) into n from user_dependencies where referenced_owner = '&1';
  verify(n = 0, 'Dependency on source schema');
  select count(*) into n from user_source where regexp_like(upper(text), '(^|[^A-Z0-9_$#])"?&1"?[[:space:]]*[.]');
  verify(n = 0, 'Source schema qualifier in imported code');
  select count(*) into n from user_constraints where status <> 'ENABLED' or validated <> 'VALIDATED';
  verify(n = 0, 'Disabled or unvalidated constraints');
  select count(*) into n from user_scheduler_jobs
   where (job_name = 'LOGGER_PURGE_JOB' and enabled = 'FALSE')
      or (job_name = 'LOGGER_UNSET_PREFS_BY_CLIENT' and enabled = 'TRUE');
  verify(n = 2, 'Scheduler jobs or enablement changed');
  logger.log('in target','dp.target');
  verify(logger.last_log_status = 'STORED' and logger.last_log_id > last_id, 'Sequence did not advance');
  begin
    update logger_prefs set pref_value = 'X' where pref_type = 'LOGGER' and pref_name = 'LEVEL';
    verify(false, 'Invalid level accepted');
  exception when others then
    if instr(sqlerrm, 'logger.set_pref') = 0 then raise; end if;
  end;
  rollback;
  logger.purge_all;
  select count(*), count(case when text = 'keep me' and logger_level = permanent_level then 1 end)
    into n, m from logger_logs where scope like 'dp.%';
  verify(n = 1 and m = 1, 'Purge did not retain only PERMANENT');
end;
/

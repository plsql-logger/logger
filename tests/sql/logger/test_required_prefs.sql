-- Dedicated regular owner. A failed validation must precede recompilation
-- (DDL would invalidate the savepoint) and must not invent default values.
set serveroutput on size unlimited
declare
  names sys.odcivarchar2list := sys.odcivarchar2list(
    'LEVEL','INSTALL_SCHEMA','LOGGER_VERSION','LOGGER_DEBUG','PLUGIN_FN_ERROR',
    'PROTECT_ADMIN_PROCS','INCLUDE_CALL_STACK','PREF_BY_CLIENT_ID_EXPIRE_HOURS',
    'PURGE_AFTER_DAYS','PURGE_MIN_LEVEL');
  n number;
begin
  for i in 1..names.count loop
    savepoint before_missing;
    delete from logger_prefs where pref_type = 'LOGGER' and pref_name = names(i);
    if sql%rowcount <> 1 then raise_application_error(-20185,'Missing initial ' || names(i)); end if;
    begin
      validate_logger;
      raise_application_error(-20185,'Validation accepted missing ' || names(i));
    exception when others then
      if sqlcode <> -20041 or instr(sqlerrm,'LOGGER.' || names(i)) = 0 then raise; end if;
    end;
    select count(*) into n from logger_prefs where pref_type = 'LOGGER' and pref_name = names(i);
    if n <> 0 then raise_application_error(-20185,'Validation changed preferences'); end if;
    rollback to before_missing;
  end loop;
end;
/

declare
  client_key constant varchar2(64) := 'TEST_' || rawtohex(sys_guid());
  original_level varchar2(255);
  procedure cleanup is
  begin
    rollback;
    logger.unset_client_level(client_key);
    if original_level is not null then logger.set_level(original_level); end if;
  end;
  procedure remove_level is
  begin
    delete from logger_prefs where pref_type = 'LOGGER' and pref_name = 'LEVEL';
    commit;
    if logger.get_pref('LEVEL') is not null or logger.ok_to_log(logger.g_error) then
      raise_application_error(-20185,'Missing LEVEL must suppress ordinary logs');
    end if;
  end;
  procedure verify_level(expected varchar2) is
  begin
    if nvl(logger.get_pref('LEVEL'),'?') <> expected or not logger.ok_to_log(logger.g_error)
       or logger.ok_to_log(logger.g_debug) <> (expected = 'DEBUG') then
      raise_application_error(-20185,'Expected committed LEVEL ' || expected);
    end if;
  end;
begin
  dbms_session.clear_identifier;
  select pref_value into original_level from logger_prefs
   where pref_type = 'LOGGER' and pref_name = 'LEVEL';
  remove_level;
  logger.set_level('DEBUG',client_key);
  if logger.get_pref('LEVEL') is not null then
    raise_application_error(-20185,'Client override changed global LEVEL');
  end if;
  savepoint caller_work;
  logger.set_level('ERROR');
  rollback to caller_work;
  verify_level('ERROR');
  remove_level;
  savepoint caller_work;
  logger.set_pref('LOGGER','LEVEL',' debug ');
  rollback to caller_work;
  verify_level('DEBUG');
  if logger.log('LEVEL restored') is null then
    raise_application_error(-20185,'Logging did not resume');
  end if;
  cleanup;
  dbms_output.put_line('Required preferences and LEVEL repair checks passed');
exception when others then
@@cleanup_on_failure.sql
end;
/

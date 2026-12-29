-- Run as the disposable owner. Keep its original settings.
set serveroutput on
declare
  l_names sys.odcivarchar2list := sys.odcivarchar2list(
    'PURGE_AFTER_DAYS','PURGE_AFTER_DAYS_DEBUG','PURGE_AFTER_DAYS_ERROR',
    'PURGE_AFTER_DAYS_INFORMATION','PURGE_AFTER_DAYS_WARNING','PURGE_AFTER_DAYS_APEX',
    'PURGE_AFTER_DAYS_SYS_CONTEXT','PURGE_AFTER_DAYS_TIMING','PREF_BY_CLIENT_ID_EXPIRE_HOURS');
  l_bad sys.odcivarchar2list := sys.odcivarchar2list(
    null,'','.5','5.','-0.5','-0,01','-0.0001','-0','-1','0','-.5','-,5','0.000');
  procedure verify(p_name varchar2, p_expected varchar2) is
    l_actual varchar2(255);
  begin
    select pref_value into l_actual from logger_prefs where pref_type='LOGGER' and pref_name=p_name;
    if l_actual is null or l_actual <> p_expected then
      raise_application_error(-20101, p_name || ' expected ' || p_expected || ', got ' || l_actual);
    end if;
  end;
begin
  savepoint retention_test;
  for i in 1 .. l_names.count loop
    logger.set_pref('LOGGER', l_names(i), '7');
    for j in 1 .. l_bad.count loop
      begin
        logger.set_pref('LOGGER', l_names(i), l_bad(j));
        raise_application_error(-20101, l_names(i) || ' accepted ' || l_bad(j));
      exception when others then
        if sqlcode <> -20000 or instr(sqlerrm,l_names(i)) = 0 then raise; end if;
      end;
      verify(l_names(i), '7');
    end loop;
    logger.set_pref('LOGGER', l_names(i), '0.5');
    verify(l_names(i), '1');
    logger.set_pref('LOGGER', l_names(i), '+1,001');
    verify(l_names(i), '2');
  end loop;
  rollback to retention_test;
  dbms_output.put_line('Retention sign checks passed for all nine preferences');
exception when others then
  rollback to retention_test;
  raise;
end;
/

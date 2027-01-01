-- VALIDATE_LOGGER must not take the size from a custom type that only looks like LOGGER.
set serveroutput on size unlimited
alter session set nls_comp = binary nls_sort = binary;
exec logger.set_pref('LOGGER', 'ERROR_HISTORY', '0')
exec logger.set_pref(unistr('L\00D6GGER'), 'ERROR_HISTORY', '5')
commit;
create or replace procedure test_history_copy(p_label varchar2, p_real varchar2) is
  l_found varchar2(100);
begin
  select listagg(case when pref_type = 'LOGGER' then 'real' else 'custom' end || '=' || pref_value, ' ')
           within group (order by pref_type)
    into l_found from logger_prefs where pref_name = 'ERROR_HISTORY';
  for r in (select history_size from logger_prefs where pref_type = 'LOGGER' and pref_name = 'LEVEL') loop
    l_found := l_found || ' copy=' || r.history_size;
  end loop;
  if l_found <> p_real || ' copy=0' then
    raise_application_error(-20100, p_label || ': ' || l_found);
  end if;
end;
/
exec test_history_copy('setup', 'real=0 custom=5')
exec validate_logger
exec test_history_copy('binary', 'real=0 custom=5')
alter session set nls_comp = linguistic nls_sort = binary_ai;
exec validate_logger
alter session set nls_comp = binary nls_sort = binary;
exec test_history_copy('linguistic', 'real=0 custom=5')
-- A missing preference is still repaired.
exec logger.set_pref('LOGGER', 'ERROR_HISTORY', '3')
delete from logger_prefs where pref_type = 'LOGGER' and pref_name = 'ERROR_HISTORY';
commit;
alter session set nls_comp = linguistic nls_sort = binary_ai;
exec validate_logger
alter session set nls_comp = binary nls_sort = binary;
exec test_history_copy('repair', 'real=0 custom=5')
exec logger.del_pref(unistr('L\00D6GGER'), 'ERROR_HISTORY')
commit;
drop procedure test_history_copy;
exec dbms_output.put_line('Error history NLS checks passed')

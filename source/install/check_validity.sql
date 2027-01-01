-- Fails with a list of invalid objects if any Logger object is not valid.
set feedback off
set serveroutput on

declare
  l_count   pls_integer;
  l_invalid varchar2(4000);
begin
  select count(*),
         listagg(object_type || ' ' || object_name, chr(10))
           within group (order by object_type, object_name)
  into l_count, l_invalid
  from user_objects
  where (object_name like 'LOGGER%'
    or object_name in ('VALIDATE_LOGGER', 'BIU_LOGGER_PREFS', 'BIU_LOGGER_APEX_ITEMS',
                       'AIUD_LOGGER_SCOPE_LEVELS'))
    and status != 'VALID';

  if l_count > 0 then
    raise_application_error(-20001, l_count || ' invalid object(s):' || chr(10) || l_invalid);
  else
    dbms_output.put_line('All Logger objects are valid.');
  end if;
end;
/

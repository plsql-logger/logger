-- Fails with a list if the uninstall script left a Logger object behind.
declare
  l_left varchar2(4000);
begin
  select listagg(object_type || ' ' || object_name, ', ') within group (order by object_name) into l_left
    from user_objects
   where (object_name like 'LOGGER%' or object_name like 'BIU\_LOGGER%' escape '\' or object_name = 'VALIDATE_LOGGER');
  if l_left is not null then raise_application_error(-20172, 'left behind: ' || l_left); end if;
end;
/

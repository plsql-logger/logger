declare
  l_count pls_integer;
  l_columns varchar2(4000);
begin
  select listagg(c.column_name, ',') within group (order by c.position)
    into l_columns
    from user_constraints k join user_cons_columns c
      on c.constraint_name = k.constraint_name and c.table_name = k.table_name
   where k.table_name = 'LOGGER_PREFS' and k.constraint_type = 'P'
     and k.constraint_name = 'LOGGER_PREFS_PK' and k.status = 'ENABLED';
  if l_columns is null or l_columns <> 'PREF_TYPE,PREF_NAME' then
    raise_application_error(-20001, 'Missing or incorrect preference primary key');
  end if;

  select count(*) into l_count from user_objects
   where status = 'VALID' and (
       (object_name = 'LOGGER' and object_type in ('PACKAGE', 'PACKAGE BODY'))
    or (object_name in ('BIU_LOGGER_PREFS', 'BIU_LOGGER_APEX_ITEMS') and object_type = 'TRIGGER')
    or (object_name = 'LOGGER_LOGS_TERSE' and object_type = 'VIEW'));
  if l_count <> 5 then
    raise_application_error(-20002, 'Missing or invalid package, triggers or terse view');
  end if;
end;
/

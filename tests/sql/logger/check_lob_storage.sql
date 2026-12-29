-- &1 is YES for a fresh installation and NO after an upgrade from 3.1.1.
-- Logging is YES in both cases.
-- Upgrades and reinstalls must keep the storage settings of existing tables.
declare
  l_found varchar2(200);
begin
  select listagg(column_name || '=' || cache || '/' || logging, ',') within group (order by column_name)
    into l_found
    from user_lobs
   where (table_name = 'LOGGER_LOGS' and column_name = 'EXTRA')
      or (table_name = 'LOGGER_LOGS_APEX_ITEMS' and column_name = 'ITEM_VALUE');
  if l_found is null or l_found <> 'EXTRA=&1/YES,ITEM_VALUE=&1/YES' then
    raise_application_error(-20001, 'Expected LOB cache/logging &1/YES, found ' || l_found);
  end if;
end;
/

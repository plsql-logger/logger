-- Pass the complete flag list as one quoted argument. REUSE SETTINGS
-- protects other settings, but cannot merge individual flags.
alter package logger compile specification plsql_ccflags='&1' reuse settings;
alter package logger compile body plsql_ccflags='&1' reuse settings;
declare
  l_count pls_integer;
begin
  select count(*) into l_count
    from user_plsql_object_settings s
    join user_objects o on o.object_name = s.name and o.object_type = s.type
   where s.name = 'LOGGER' and s.type in ('PACKAGE', 'PACKAGE BODY')
     and o.status = 'VALID'
     and replace(s.plsql_ccflags, ' ', '') = '&1';
  if l_count <> 2 then
    raise_application_error(-20001, 'LOGGER spec or body invalid or compiled with unexpected flags');
  end if;
end;
/

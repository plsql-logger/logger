-- Run as the owner after an upgrade. Arguments: grantee, release directory.
grant delete on logger_logs to &1;
grant update on logger_prefs to &1;
-- An application may store its own preference of the same name.
exec logger.set_pref('APP','LOGGER_VERSION','3.1.1')
exec logger.set_pref(unistr('L\00D3GGER'),'LOGGER_VERSION','3.1.1')
commit;
-- The installer must compare exactly, whatever the session uses.
alter session set nls_sort = binary_ai;
alter session set nls_comp = linguistic;
@"&2/logger_install.sql"
declare
  l_delete number;
  l_update number;
  l_version varchar2(255) := logger.get_pref('LOGGER_VERSION', unistr('L\00D3GGER'));
begin
  select count(case when table_name = 'LOGGER_LOGS' and privilege = 'DELETE' then 1 end),
         count(case when table_name = 'LOGGER_PREFS' and privilege = 'UPDATE' then 1 end)
    into l_delete, l_update from user_tab_privs_made where grantee = upper('&1');
  if l_delete <> 1 or l_update <> 0 then
    raise_application_error(-20174, 'expected only DELETE, found DELETE=' || l_delete || ' UPDATE=' || l_update);
  end if;
  if nvl(l_version, '?') <> '3.1.1' then
    raise_application_error(-20174, 'installer changed an application preference to ' || l_version);
  end if;
end;
/
revoke delete on logger_logs from &1;
exec logger.del_pref('APP','LOGGER_VERSION')
alter session set nls_comp = binary;
exec logger.del_pref(unistr('L\00D3GGER'),'LOGGER_VERSION')
commit;

-- Check the upgrade before any manual repair or recompilation.
declare
  n number;
  new_id number;
  procedure expect(p_actual varchar2, p_expected varchar2, p_name varchar2) is
  begin
    if p_actual is null or p_actual <> p_expected then
      raise_application_error(-20100,'Unexpected ' || p_name || ' after upgrade');
    end if;
  end;
begin
  expect(logger.g_logger_version, '&1', 'package version');
  expect(logger.get_pref('LOGGER_VERSION'), '&1', 'stored version');
  expect(logger.get_pref('LEVEL'), 'WARNING', 'global level');
  expect(logger.get_pref('PURGE_AFTER_DAYS'), '47', 'retention');
  expect(logger.get_pref('MARKER','PATCH_TEST'), 'keep me', 'custom preference');
  expect(logger.get_pref('PLUGIN_FN_ERROR'), 'PATCH_PLUGIN', 'plugin setting');

  select count(*) into n from logger_logs l join patch_before b
    on b.id = l.id and b.time_stamp = l.time_stamp
   where l.scope = 'patch.before' and l.text = 'prior release' and l.ref_id = 'patch-1'
     and dbms_lob.compare(l.extra, to_clob('original details')) = 0;
  if n <> 1 then raise_application_error(-20100,'Original log changed or missing'); end if;

  select count(*) into n from user_tab_privs_made where grantee = '&2'
    and ((table_name = 'LOGGER' and privilege = 'EXECUTE')
      or (table_name = 'LOGGER_LOGS' and privilege in ('READ','DELETE')));
  if n <> 3 then raise_application_error(-20100,'Consumer grants changed'); end if;

  new_id := logger.log_error('after upgrade','patch.after');
  select count(*) into n from patch_hits where id = new_id;
  if n <> 1 then raise_application_error(-20100,'Plugin did not record the new log'); end if;
end;
/
exec logger.set_pref('LOGGER','PLUGIN_FN_ERROR','NONE')
commit;
drop procedure patch_plugin;
drop table patch_hits purge;
drop table patch_before purge;

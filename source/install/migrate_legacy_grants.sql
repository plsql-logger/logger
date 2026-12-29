-- Runs before logger_prefs.sql, which replaces the version of the previous installation.
-- Report effective direct grants before changing legacy rights. Retain
-- existing read grants, never infer a reader from UPDATE or DELETE.
prompt Existing Logger object grants before migration
prompt Review remaining write grants manually. UPDATE on LOGGER_PREFS is revoked. An upgrade from 3.x also revokes DELETE on LOGGER_LOGS.
select grantee, table_name, privilege, grantable
from user_tab_privs_made
where table_name in ('LOGGER', 'LOGGER_LOGS', 'LOGGER_LOGS_APEX_ITEMS',
  'LOGGER_PREFS', 'LOGGER_PREFS_BY_CLIENT_ID', 'LOGGER_LOGS_TERSE',
  'LOGGER_LOGS_5_MIN', 'LOGGER_LOGS_60_MIN')
order by grantee, table_name, privilege;

declare
  l_grantee varchar2(261);
  l_legacy pls_integer;
  l_typed pls_integer;
begin
  -- 3.x granted DELETE to every consumer. A later grant is a decision of the owner.
  select count(*) into l_legacy from user_tables where table_name = 'LOGGER_PREFS';
  if l_legacy = 1 then
    select count(*) into l_typed from user_tab_columns
      where table_name = 'LOGGER_PREFS' and column_name = 'PREF_TYPE';
    execute immediate q'~select count(*) from logger_prefs where pref_name = 'LOGGER_VERSION'
      and regexp_like(pref_value, '^[1-3][.]')~' ||
      case when l_typed = 1 then q'~ and pref_type = 'LOGGER'~' end into l_legacy;
  end if;

  for r in (
    select grantee, table_name, privilege
    from user_tab_privs_made
    where grantor = user
      and (
        (table_name = 'LOGGER_PREFS' and privilege = 'UPDATE')
        or (table_name = 'LOGGER_LOGS' and privilege = 'DELETE' and l_legacy > 0)
      )
  ) loop
    begin
      l_grantee := case
        when r.grantee = 'PUBLIC' then 'PUBLIC'
        else sys.dbms_assert.enquote_name(r.grantee, false)
      end;

      execute immediate 'revoke ' || r.privilege || ' on ' || r.table_name || ' from ' || l_grantee;
    exception
      when others then
        raise_application_error(
          -20000,
          'Failed to migrate ' || r.privilege || ' grant on ' || r.table_name ||
          ' for grantee ' || r.grantee || ': ' || sqlerrm);
    end;
  end loop;
end;
/

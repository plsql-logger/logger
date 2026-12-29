whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
define from_user = '&1'
declare
  l_owner varchar2(128) := upper(sys.dbms_assert.schema_name(upper('&from_user')));
begin
  if sys_context('USERENV','SESSION_USER') <> sys_context('USERENV','CURRENT_SCHEMA')
     or l_owner = user or instr(l_owner,'"') > 0 then
    raise_application_error(-20041, 'Connect as consumer and specify the Logger owner');
  end if;
  for o in (
    select o.object_name, o.object_type, s.table_owner, s.table_name, s.db_link
    from user_objects o left join user_synonyms s on s.synonym_name = o.object_name
    where o.object_type in ('TABLE','VIEW','SYNONYM','SEQUENCE','PACKAGE','TYPE','PROCEDURE','FUNCTION','MATERIALIZED VIEW')
      and o.object_name in ('LOGGER','LOGGER_LOGS','LOGGER_LOGS_APEX_ITEMS','LOGGER_PREFS',
        'LOGGER_PREFS_BY_CLIENT_ID','LOGGER_LOGS_5_MIN','LOGGER_LOGS_60_MIN','LOGGER_LOGS_TERSE')
  ) loop
    if o.object_type <> 'SYNONYM' or o.table_owner is null or o.table_owner <> l_owner
       or o.table_name <> o.object_name or o.db_link is not null then
      raise_application_error(-20041, 'Refusing to replace ' || o.object_name);
    end if;
  end loop;
end;
/
create or replace synonym logger for &from_user..logger;
create or replace synonym logger_logs for &from_user..logger_logs;
create or replace synonym logger_logs_apex_items for &from_user..logger_logs_apex_items;
create or replace synonym logger_prefs for &from_user..logger_prefs;
create or replace synonym logger_prefs_by_client_id for &from_user..logger_prefs_by_client_id;
create or replace synonym logger_logs_5_min for &from_user..logger_logs_5_min;
create or replace synonym logger_logs_60_min for &from_user..logger_logs_60_min;
create or replace synonym logger_logs_terse for &from_user..logger_logs_terse;

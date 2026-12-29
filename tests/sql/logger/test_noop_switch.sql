-- Dedicated regular owner. Pass the unpacked release directory. Switch to
-- no-op and back in one session. The no-op compiler flag must not survive in
-- the triggers, and unchanged level constraints must not be rebuilt.
set serveroutput on size unlimited
-- LAST_CHANGE dates from the earlier installation. A rebuild below is always later.
variable level_checks varchar2(80)
begin
  select listagg(to_char(last_change, 'YYYYMMDDHH24MISS'), ',') within group (order by constraint_name)
    into :level_checks
    from user_constraints
   where constraint_name in ('LOGGER_LOGS_LVL_CK', 'LOGGER_PREFS_BY_CLIENT_ID_CK1');
end;
/
@"&1/logger_no_op.sql"
@"&1/logger_install.sql"
declare
  l_count number;
  procedure check_result(p_ok boolean, p_label varchar2) is
  begin
    if not nvl(p_ok, false) then raise_application_error(-20148, p_label); end if;
  end;
  procedure check_triggers(p_label varchar2) is
  begin
    select count(*) into l_count from user_plsql_object_settings
     where type = 'TRIGGER' and name in ('BIU_LOGGER_PREFS', 'BIU_LOGGER_APEX_ITEMS')
       and plsql_ccflags is null;
    check_result(l_count = 2, p_label || ' trigger flags');
    begin
      update logger_prefs set pref_value = 'INVALID'
       where pref_type = 'LOGGER' and pref_name = 'LEVEL';
      rollback;
      raise_application_error(-20148, p_label || ' accepted a direct preference change');
    exception when others then
      if sqlcode <> -20001 then raise; end if;
    end;
  end;
begin
  check_triggers('reinstall');
  select case when listagg(to_char(last_change, 'YYYYMMDDHH24MISS'), ',')
           within group (order by constraint_name) = :level_checks then count(*) else 0 end
    into l_count
    from user_constraints
   where constraint_name in ('LOGGER_LOGS_LVL_CK', 'LOGGER_PREFS_BY_CLIENT_ID_CK1');
  check_result(l_count = 2, 'unchanged level constraint was rebuilt');

  -- Repair an installation already affected by the leftover flag.
  execute immediate q'!alter session set plsql_ccflags='logger_no_op_install:true'!';
  execute immediate 'alter trigger biu_logger_prefs compile';
  execute immediate 'alter trigger biu_logger_apex_items compile';
  execute immediate 'begin validate_logger; end;';
  check_triggers('validate_logger');
  execute immediate q'!alter session set plsql_ccflags=''!';
  dbms_output.put_line('No-op switch checks passed');
end;
/

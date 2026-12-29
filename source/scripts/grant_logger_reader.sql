whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
-- Log data only. Grant package access separately for Logger API calls.
define to_user = '&1'
declare
  l_target varchar2(128) := upper(sys.dbms_assert.simple_sql_name('&to_user'));
  l_count pls_integer;
begin
  if sys_context('USERENV','SESSION_USER') <> sys_context('USERENV','CURRENT_SCHEMA')
     or l_target is null or l_target in ('PUBLIC',user) or instr(l_target,'"') > 0 then
    raise_application_error(-20041, 'Connect as owner and specify a trusted user or role');
  end if;
  select count(*) into l_count from user_objects where status = 'VALID'
    and ((object_type = 'TABLE' and object_name = 'LOGGER_LOGS') or
         (object_type = 'VIEW' and object_name in ('LOGGER_LOGS_5_MIN','LOGGER_LOGS_60_MIN','LOGGER_LOGS_TERSE')));
  if l_count <> 4 then raise_application_error(-20041, 'Missing or invalid Logger reader objects'); end if;
end;
/
grant read on logger_logs to &to_user;
grant read on logger_logs_5_min to &to_user;
grant read on logger_logs_60_min to &to_user;
grant read on logger_logs_terse to &to_user;

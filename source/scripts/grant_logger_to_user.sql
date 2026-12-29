whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
-- Package access only. Review PROTECT_ADMIN_PROCS before granting EXECUTE.
define to_user = '&1'
declare
  l_target varchar2(128) := upper(sys.dbms_assert.simple_sql_name('&to_user'));
begin
  if sys_context('USERENV','SESSION_USER') <> sys_context('USERENV','CURRENT_SCHEMA')
     or l_target is null or l_target in ('PUBLIC',user) or instr(l_target,'"') > 0 then
    raise_application_error(-20041, 'Connect as owner and specify a trusted user or role');
  end if;
end;
/
grant execute on logger to &to_user;

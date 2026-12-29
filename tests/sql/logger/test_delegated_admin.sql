-- Disposable consumer with explicit EXECUTE on the three objects below.
-- Pass the owner name. The owner must first set PROTECT_ADMIN_PROCS to FALSE.
whenever sqlerror exit failure rollback
set serveroutput on
begin
  savepoint before_admin;
  &1..logger.set_pref('LOGGER','INCLUDE_CALL_STACK','TRUE');
  rollback to before_admin;

  for name in (select 'NONE' value from dual union all select 'TEST_CALLBACK' from dual) loop
    begin
      &1..logger.set_pref(' logger ',' plugin_fn_error ',name.value);
      raise_application_error(-20181, 'Consumer changed the plugin');
    exception when others then
      if sqlcode <> -20000 or instr(sqlerrm,'PLUGIN_FN_ERROR') = 0 then raise; end if;
    end;
  end loop;

  begin
    &1..logger_configure;
    raise_application_error(-20181, 'Consumer ran LOGGER_CONFIGURE');
  exception when others then
    if sqlcode <> -20041 or instr(sqlerrm,'LOGGER_CONFIGURE') = 0 then raise; end if;
  end;
  begin
    &1..validate_logger;
    raise_application_error(-20181, 'Consumer ran VALIDATE_LOGGER');
  exception when others then
    if sqlcode <> -20041 then raise; end if;
  end;
  rollback to before_admin;
  dbms_output.put_line('Delegated administration checks passed');
end;
/

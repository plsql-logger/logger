-- Disposable consumer with explicit EXECUTE on the three objects below.
-- Pass the owner name. The owner must first set PROTECT_ADMIN_PROCS to FALSE.
-- The script finishes with PROTECT_ADMIN_PROCS set to TRUE.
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

-- Enable the protection after a serializable transaction has started. Reads in
-- that transaction can leave the former value in the result cache.
commit;
set transaction isolation level serializable;
select count(*) from user_objects where rownum = 1;
declare
  pragma autonomous_transaction;
begin
  &1..logger.set_pref('LOGGER','PROTECT_ADMIN_PROCS','TRUE');
  commit;
end;
/
declare
  l_value varchar2(255);

  procedure expect_refused(p_when in varchar2) is
  begin
    for i in 1..2 loop
      begin
        if i = 1 then
          &1..logger.set_level('DEBUG');
        else
          &1..logger.set_pref('LOGGER','PROTECT_ADMIN_PROCS','FALSE');
        end if;
        raise_application_error(-20181, 'Consumer call '||i||' allowed '||p_when);
      exception when others then
        if sqlcode <> -20000 or instr(sqlerrm,'not authorized') = 0 then raise; end if;
      end;
    end loop;
  end expect_refused;
begin
  -- Oracle 23ai caches a result only after repeated calls.
  for i in 1..3 loop
    l_value := &1..logger.get_pref('PROTECT_ADMIN_PROCS');
  end loop;
  expect_refused('in the older transaction');
  commit;
  expect_refused('after the older transaction');
  dbms_output.put_line('Protection checks passed');
end;
/

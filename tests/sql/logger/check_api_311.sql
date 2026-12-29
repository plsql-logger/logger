-- Each old overload must retain its argument positions, names, modes,
-- defaults (presence), types and return type. Extra inputs must be optional.
declare
  l_count pls_integer := 0;
begin
  for old in (select * from api_old_calls) loop
    select count(*) into l_count
    from user_procedures p
    where p.object_name = 'LOGGER' and p.procedure_name = old.procedure_name
      and not exists (
        select position, argument_name, data_type, in_out, defaulted, type_subname
        from api_old_args where subprogram_id = old.subprogram_id
        minus
        select position, argument_name, data_type, in_out, defaulted, type_subname
        from user_arguments
        where package_name = 'LOGGER' and subprogram_id = p.subprogram_id and data_level = 0
      )
      and not exists (
        select 1 from user_arguments a
        where a.package_name = 'LOGGER' and a.subprogram_id = p.subprogram_id
          and a.data_level = 0 and a.defaulted = 'N'
          and not exists (
            select 1 from api_old_args b
            where b.subprogram_id = old.subprogram_id and b.position = a.position
          )
      );
    if l_count = 0 then
      raise_application_error(-20004, 'Incompatible 3.1.1 signature: ' ||
                              old.procedure_name || ' #' || old.subprogram_id);
    end if;
  end loop;
end;
/
-- Recompile inside PL/SQL so expected warnings do not produce SP2-0805.
declare
  l_count pls_integer;
begin
  execute immediate q'[alter procedure api_311_caller compile plsql_warnings='ENABLE:06020' reuse settings]';
  select count(distinct line) into l_count from user_errors
   where name = 'API_311_CALLER' and type = 'PROCEDURE'
     and attribute = 'WARNING' and message_number = 6020;
  -- Context constant and stub, legacy parameters, plugin getter and formatting.
  if l_count <> 5 then
    raise_application_error(-20007, 'Expected five deprecated references, found ' || l_count);
  end if;
end;
/
begin
  api_311_caller;
end;
/
drop procedure api_311_caller;
drop table api_old_args purge;
drop table api_old_calls purge;

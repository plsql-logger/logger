-- Run without application data. This exercises the same handler included
-- in the session, status, failure-isolation and optional APEX tests.
set serveroutput on
declare
  l_calls pls_integer := 0;
  procedure probe(p_native boolean, p_fail_cleanup boolean) is
    procedure cleanup is
    begin
      l_calls := l_calls + 1;
      if p_fail_cleanup then raise_application_error(-20198, 'secondary failure'); end if;
    end;
  begin
    begin
      if p_native then raise zero_divide; end if;
      raise_application_error(-20199, 'primary failure');
    exception when others then
@@cleanup_on_failure.sql
    end;
    raise_application_error(-20187, 'Primary error swallowed');
  exception when others then
    if sqlcode <> (case when not p_native then -20199 when p_fail_cleanup then -20189 else -1476 end)
       or instr(sqlerrm, case when p_native then 'ORA-01476' else 'primary failure' end) = 0
       or (p_fail_cleanup and instr(sqlerrm, 'secondary failure') = 0) then
      raise;
    end if;
  end;
begin
  probe(false, false);
  probe(false, true);
  probe(true, false);
  probe(true, true);
  if l_calls <> 4 then raise_application_error(-20188, 'Missing cleanup'); end if;
  dbms_output.put_line('Cleanup and error propagation checks passed');
end;
/

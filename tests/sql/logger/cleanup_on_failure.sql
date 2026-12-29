-- Include inside WHEN OTHERS. Each test supplies its own cleanup procedure.
-- A second raise_application_error can clear the pending exception (ORA-21002).
declare
  l_code constant number := sqlcode;
  l_error constant varchar2(32767) := dbms_utility.format_error_stack || dbms_utility.format_error_backtrace;
begin
  cleanup;
exception when others then
  -- Keep the assertion code when possible. Native codes cannot be passed
  -- to raise_application_error, so retain them in the original diagnostic.
  raise_application_error(
    case when l_code between -20999 and -20000 then l_code else -20189 end,
    substrb(case when l_code between -20999 and -20000
                 then regexp_replace(l_error, '^ORA-[0-9]+: ', '')
                 else l_error end, 1, 1500) || chr(10) || 'Cleanup failed: ' || substrb(sqlerrm, 1, 500));
end;
raise;

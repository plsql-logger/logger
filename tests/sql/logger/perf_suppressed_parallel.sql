-- Fresh sessions sharing an owner at ERROR. Do not change settings in workers.
set serveroutput on
declare
  l_start timestamp with time zone;
  c_calls constant pls_integer := 80000;
begin
  if logger.ok_to_log(logger.g_debug) then
    raise_application_error(-20196, 'Set global ERROR before starting workers');
  end if;
  for i in 1 .. 1000 loop logger.log('hidden'); end loop;
  l_start := systimestamp;
  for i in 1 .. c_calls loop logger.log('hidden'); end loop;
  dbms_output.put_line('CACHE parallel calls=' || c_calls || ' elapsed=' || (systimestamp - l_start));
  if logger.last_log_id is not null or logger.log_failure_count <> 0 then
    raise_application_error(-20197, 'Parallel calls wrote rows or failed');
  end if;
end;
/

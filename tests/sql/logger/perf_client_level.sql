-- Fresh owner session, default DEBUG level, no concurrent expiry cleanup.
set serveroutput on
declare
  c_id constant varchar2(64) := 'LOGGER_PERF_' || rawtohex(sys_guid());
  c_iterations constant pls_integer := 10000;
  procedure cleanup is
  begin
    dbms_session.clear_identifier;
    logger.unset_client_level(c_id);
  end;
  procedure measure(p_case varchar2, p_allowed boolean, p_rows pls_integer) is
    l_start timestamp with time zone;
    l_rows pls_integer;
  begin
    select count(*) into l_rows from logger_prefs_by_client_id where client_id = c_id;
    if l_rows <> p_rows then
      raise_application_error(-20190, 'Unexpected override count for ' || p_case);
    end if;
    l_start := systimestamp;
    for i in 1 .. c_iterations loop
      if logger.ok_to_log(logger.g_debug) = p_allowed then
        null;
      else
        raise_application_error(-20191, 'Unexpected DEBUG decision for ' || p_case);
      end if;
    end loop;
    dbms_output.put_line('CLIENT_LEVEL ' || p_case || ' calls=' || c_iterations ||
      ' elapsed=' || (systimestamp - l_start));
  end;
begin
  dbms_session.set_identifier(c_id);
  measure('missing', true, 0);
  logger.set_level('ERROR', c_id, 'FALSE', 1);
  measure('active', false, 1);
  logger.set_level('ERROR', c_id, 'FALSE', 0);
  dbms_session.sleep(1.1);
  measure('expired', true, 1);
  cleanup;
exception when others then
@@cleanup_on_failure.sql
end;
/

-- Fresh disposable owner session only. Run once per sample. No cache administration.
set serveroutput on
declare
  l_start timestamp with time zone;
  l_level constant varchar2(30) := logger.get_pref('LEVEL');
  l_scope constant varchar2(64) := 'perf_' || lower(rawtohex(sys_guid()));
  l_rows number;
  l_before number;
  c_calls constant pls_integer := 100000;

  procedure report(p_case varchar2, p_calls pls_integer) is
    l_elapsed interval day to second := systimestamp - l_start;
  begin
    dbms_output.put_line('CACHE ' || p_case || ' calls=' || p_calls || ' elapsed=' || l_elapsed);
  end;

  procedure gate(p_case varchar2, p_expected pls_integer, p_calls pls_integer := c_calls) is
    l_allowed pls_integer := 0;
  begin
    l_start := systimestamp;
    for i in 1 .. p_calls loop
      if logger.ok_to_log(logger.g_debug) then l_allowed := l_allowed + 1; end if;
    end loop;
    report(p_case, p_calls);
    if l_allowed <> p_expected then raise_application_error(-20194, p_case); end if;
  end;

  procedure cleanup is
  begin
    rollback;
    dbms_session.clear_identifier;
    logger.set_level(l_level);
  end;
begin
  logger.set_level('DEBUG');
  gate('warmup', 5000, 5000);
  gate('allow', c_calls);
  logger.set_level('ERROR');
  gate('deny', 0);
  -- Dedicated idle schema. Timer rows can have NULL scope.
  select count(*) into l_before from logger_logs;
  l_start := systimestamp;
  for i in 1 .. c_calls loop
    logger.log('hidden', l_scope);
  end loop;
  report('suppressed', c_calls);
  l_start := systimestamp;
  for i in 1 .. c_calls loop
    logger.time_start('tm', false);
    logger.time_stop('tm');
  end loop;
  report('timer_pair', c_calls);
  dbms_session.set_identifier(l_scope);
  gate('missing_client', 0);
  dbms_session.clear_identifier;
  logger.set_pref('BENCH', l_scope, 'pending');
  gate('pending_pref', 0, 10000);
  rollback;
  select count(*) into l_rows from logger_logs;
  if l_rows <> l_before or logger.log_failure_count <> 0 then
    raise_application_error(-20195, 'Suppressed calls wrote rows or failed');
  end if;
  cleanup;
exception when others then
@@cleanup_on_failure.sql
end;
/

-- Named and mixed calls to the 27.1 extensions, at the default DEBUG level.
declare
  l_unit varchar2(64) := 'API27_' || rawtohex(sys_guid());
  l_scope varchar2(64) := lower(l_unit);
  l_id number;
  l_count pls_integer;
  l_interval interval day to second;
begin
  logger.set_level(logger.g_debug_name);
  logger.time_start(l_unit, null);
  logger.time_stop(l_unit, p_level => logger.g_timing);
  logger.time_start(l_unit, p_scope => l_scope, p_level => logger.g_timing);
  logger.time_stop(l_unit, p_level => logger.g_timing);
  select count(*) into l_count from logger_logs where unit_name = l_unit;
  if l_count <> 0 then raise_application_error(-20005, 'Explicit TIMING bypassed DEBUG threshold'); end if;

  logger.time_start(l_unit, true, l_scope, logger.g_debug);
  l_interval := logger.time_stop_ds_interval(l_unit, p_scope => l_scope);
  select count(*) into l_count from logger_logs
   where scope = l_scope and ((text like 'START:%' and logger_level = 16)
                           or (text not like 'START:%' and logger_level = 32));
  if l_interval is null or l_count <> 2 then
    raise_application_error(-20006, 'Timer scope or stored level changed');
  end if;

  logger.ins_logger_logs(logger.g_debug, 'positional', l_scope, null, null, null, null, l_id, 'ref-1');
  select count(*) into l_count from logger_logs where id = l_id and ref_id = 'ref-1';
  if l_count <> 1 then raise_application_error(-20007, 'Positional REF_ID failed'); end if;

  logger.ins_logger_logs(p_logger_level => logger.g_debug, p_text => 'named',
                         p_scope => l_scope, p_ref_id => 'ref-2', po_id => l_id);
  select count(*) into l_count from logger_logs where id = l_id and ref_id = 'ref-2';
  if l_count <> 1 then raise_application_error(-20008, 'Named REF_ID failed'); end if;
end;
/

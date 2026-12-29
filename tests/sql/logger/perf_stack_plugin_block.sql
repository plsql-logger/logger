-- Internal include for perf_stack_plugin.sql
exec logger.set_pref('LOGGER','PLUGIN_FN_ERROR','&2')
commit;
exec logger_configure
declare
  c_enabled constant boolean := '&2' = 'PERF_CALLBACK';
  c_calls constant pls_integer := 1000;
  c_warm constant pls_integer := 100;
  l_flags varchar2(4000);

  procedure sample(p_round pls_integer, p_case varchar2, p_stack varchar2,
                   p_dispatch boolean default false) is
    l_scope varchar2(64) := 'perf_' || lower(rawtohex(sys_guid()));
    l_start timestamp with time zone;
    l_elapsed interval day to second;
    l_us number;
    l_rows pls_integer;
    l_stacks pls_integer;
    l_extra clob;
    l_mode varchar2(10) := case when p_dispatch then 'CALLBACK'
                              when c_enabled then 'COMPILED' else 'OFF' end;
  begin
    logger.set_pref('LOGGER','INCLUDE_CALL_STACK',p_stack);
    commit; -- Measure committed preferences with normal result-cache access.
    if p_case = 'INFO' and &3 > 0 then
      l_extra := to_clob(rpad('payload', &3, 'x'));
    end if;
    perf_callback_count.calls := 0;
    for i in 1 .. c_warm + c_calls loop
      if i = c_warm + 1 then l_start := systimestamp; end if;
      case p_case
        when 'DEBUG' then logger.log('probe', l_scope);
        when 'INFO' then logger.log_information('probe', l_scope, l_extra);
        when 'ERROR' then
          begin
            raise_application_error(-20001, 'probe');
          exception when others then
            logger.log_error('probe', l_scope);
          end;
      end case;
    end loop;
    l_elapsed := systimestamp - l_start;
    l_us := (extract(day from l_elapsed)*86400 + extract(hour from l_elapsed)*3600
          + extract(minute from l_elapsed)*60 + extract(second from l_elapsed))*1e6 / c_calls;

    select count(*), count(call_stack) into l_rows, l_stacks
      from logger_logs where scope = l_scope
       and logger_level = case p_case when 'DEBUG' then logger.g_debug
                         when 'INFO' then logger.g_information else logger.g_error end
       and (p_case <> 'INFO' or nvl(dbms_lob.getlength(extra),0) = &3)
       and (p_case <> 'ERROR' or error_code = -20001);
    if l_rows <> c_warm + c_calls or logger.log_failure_count <> 0
       or l_stacks <> (case when p_stack = 'TRUE' or p_case = 'ERROR' then l_rows else 0 end)
       or perf_callback_count.calls <> (case when p_dispatch then l_rows else 0 end) then
      raise_application_error(-20196, p_case || ' ' || l_mode || ' rows=' || l_rows ||
        ' stacks=' || l_stacks || ' callbacks=' || perf_callback_count.calls ||
        ' failures=' || logger.log_failure_count);
    end if;
    dbms_output.put_line('PERF &1 ' || p_round || ' ' || l_mode || ' ' || p_case ||
      ' ' || p_stack || ' ' || c_calls || ' ' || to_char(l_us,'FM9999990.000'));
  end;

  procedure errors(p_round pls_integer, p_dispatch boolean) is
  begin
    logger.set_pref('LOGGER','PLUGIN_FN_ERROR',case when p_dispatch then 'PERF_CALLBACK' else 'NONE' end);
    sample(p_round, 'ERROR', 'TRUE', p_dispatch);
  end;
begin
  select plsql_ccflags into l_flags from user_plsql_object_settings
   where name = 'LOGGER' and type = 'PACKAGE BODY';
  if instr(replace(upper(l_flags),' ',''), 'LOGGER_PLUGIN_ERROR:' ||
      case when c_enabled then 'TRUE' else 'FALSE' end) = 0 or l_flags is null then
    raise_application_error(-20197, 'Unexpected compile flags ' || l_flags);
  end if;
  for i in 1 .. 3 loop
    logger.set_pref('LOGGER','PLUGIN_FN_ERROR','NONE');
    if mod(i + &1, 2) = 0 then
      sample(i,'DEBUG','FALSE');
      sample(i,'DEBUG','TRUE');
      sample(i,'INFO','FALSE');
      sample(i,'INFO','TRUE');
      errors(i,false);
      if c_enabled then errors(i,true); end if;
    else
      if c_enabled then errors(i,true); end if;
      errors(i,false);
      sample(i,'INFO','TRUE');
      sample(i,'INFO','FALSE');
      sample(i,'DEBUG','TRUE');
      sample(i,'DEBUG','FALSE');
    end if;
  end loop;
end;
/

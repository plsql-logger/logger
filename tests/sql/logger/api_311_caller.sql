-- Compile this caller against the unmodified 3.1.1 fixture. Execute the
-- same stored source again after upgrading the Logger package.
create or replace procedure api_311_caller is
  l_unit varchar2(64) := 'API311_' || rawtohex(sys_guid());
  l_id logger_logs.id%type;
  l_seconds number;
  l_count pls_integer;
  l_params logger.tab_param := logger.gc_empty_tab_param;
  l_rec logger.rec_logger_log;
begin
  -- Exercise the legacy public symbols before and after the upgrade.
  if logger.g_context_name is null then
    raise_application_error(-20005, 'Missing legacy namespace constant');
  end if;
  logger.null_global_contexts;
  l_rec := logger.get_plugin_rec(logger.g_error);
  logger.sqlplus_format;
  if l_params.count <> 0 or logger.g_pref_type_logger <> 'LOGGER' then
    raise_application_error(-20006, 'Unexpected legacy parameter or preference default');
  end if;
  logger.time_start(l_unit, false);
  l_seconds := logger.time_stop_seconds(l_unit, null, false);
  select count(*) into l_count from logger_logs where unit_name = l_unit;
  if l_seconds is null or l_count <> 0 then
    raise_application_error(-20001, 'Positional FALSE must run a timer without writing');
  end if;

  logger.time_start(l_unit, true);
  logger.time_stop(l_unit);
  select count(*) into l_count from logger_logs
   where unit_name = l_unit and logger_level = 32;
  if l_count <> 2 then
    raise_application_error(-20002, 'Expected TIMING start and stop at DEBUG');
  end if;

  logger.ins_logger_logs(logger.g_debug, 'legacy insert', 'api.311', 'stack',
                         l_unit, '37', to_clob('payload'), l_id);
  select count(*) into l_count from logger_logs
   where id = l_id and text = 'legacy insert' and scope = 'api.311'
     and call_stack = 'stack' and unit_name = l_unit and line_no = '37'
     and dbms_lob.compare(extra, to_clob('payload')) = 0;
  if l_count <> 1 then
    raise_application_error(-20003, 'Positional insert lost the returned ID or payload');
  end if;
end;
/
begin
  api_311_caller;
end;
/

-- Use Oracle's resolved types, including parameters anchored via %TYPE.
create table api_old_args as
select subprogram_id, position, argument_name, data_type, in_out, defaulted, type_subname
from user_arguments where package_name = 'LOGGER' and data_level = 0;

-- USER_ARGUMENTS omits procedures without parameters.
create table api_old_calls as
select procedure_name, subprogram_id from user_procedures
where object_name = 'LOGGER' and procedure_name is not null;

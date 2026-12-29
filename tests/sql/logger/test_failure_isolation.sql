-- Dedicated test owner only. Fail exactly the inserts selected below.
declare
  l_count number;
  l_created boolean := false;
  l_level logger_prefs.pref_value%type;
  l_before number := logger.log_failure_count;
  l_id number;
  l_trace varchar2(32767);
  procedure check_result(p_ok boolean, p_label varchar2) is
  begin
    if p_ok then return; end if;
    raise_application_error(-20142, p_label || ' status=' || logger.last_log_status ||
      ' code=' || logger.last_log_error_code || ' id=' || logger.last_log_id);
  end;
  procedure seed is
  begin
    logger.log('seed');
    check_result(logger.last_log_id is not null and logger.last_log_status = 'STORED'
      and logger.last_log_error_code is null, 'seed');
  end;
  procedure cleanup is
  begin
    if l_created then
      execute immediate 'drop trigger test_logger_reject';
      l_created := false;
    end if;
    logger.clear_scope_filters;
    if l_level is not null then logger.set_level(l_level); end if;
  end;
begin
  select pref_value into l_level from logger_prefs where pref_type='LOGGER' and pref_name='LEVEL';
  execute immediate q'~create trigger test_logger_reject
before insert on logger_logs for each row
when (new.scope = 'test.reject')
begin
  raise_application_error(-20141, 'forced insert failure');
end;~';
  l_created := true;
  logger.set_level('DEBUG');
  logger.deny_scope('test.skip');
  seed;
  logger.log_info('ignored', 'test.skip');
  check_result(logger.last_log_id is null and logger.last_log_status = 'SKIPPED', 'procedure filter');
  seed;
  l_id := logger.log_error('ignored', 'test.skip');
  check_result(l_id is null and logger.last_log_id is null and logger.last_log_status = 'SKIPPED', 'function filter');
  logger.clear_scope_filters;
  seed;
  logger.log_error('rejected', 'test.reject');
  check_result(logger.last_log_id is null and logger.last_log_status = 'INSERT_FAILED'
    and logger.last_log_error_code = -20141, 'procedure failure');
  seed;
  l_id := logger.log('rejected', 'test.reject');
  check_result(l_id is null and logger.last_log_id is null and logger.last_log_status = 'INSERT_FAILED'
    and logger.log_failure_count = l_before + 2, 'function failure');
  seed;
  begin
    raise_application_error(-20143, 'original exception');
  exception when others then
    l_trace := dbms_utility.format_error_backtrace;
    logger.log_error(null, 'test.reject');
    check_result(sqlcode = -20143 and dbms_utility.format_error_backtrace = l_trace, 'preserve exception');
    l_id := logger.log_error();
    select count(*) into l_count from logger_logs where id = l_id and error_code = -20143
      and text like '%original exception%' and instr(call_stack, 'ORA-20143') > 0;
    check_result(l_count = 1, 'default text and error code');
    logger.log_error('explicit');
    l_id := logger.last_log_id;
    select count(*) into l_count from logger_logs where id = l_id and error_code = -20143 and text = 'explicit';
    check_result(l_count = 1, 'explicit text');
  end;
  l_id := logger.log_error('no exception');
  select count(*) into l_count from logger_logs where id = l_id and error_code is null;
  check_result(l_count = 1, 'no stale application code');
  seed;
  logger.deny_scope('test.skip');
  -- An active filter forces scope normalization before persistence.
  logger.log('oversized scope', rpad('x', 4001, 'x'));
  check_result(logger.last_log_id is null and logger.last_log_status = 'LOG_FAILED'
    and logger.last_log_error_code = -6502, 'scope filtering failure');
  logger.clear_scope_filters;
  cleanup;
  dbms_output.put_line('Failure isolation checks passed');
exception when others then
@@cleanup_on_failure.sql
end;
/

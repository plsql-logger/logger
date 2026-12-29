-- Keep each machine-readable worker and bucket record on one SQL*Plus line.
set linesize 32767
set serveroutput on size unlimited
set feedback off
set verify off
alter session set nls_numeric_characters = '.,';

define run_id = '&1'
define worker_id = '&2'
define iterations = '&3'
define workload = '&4'
-- Optional 5th arg: number of equal-sized timing buckets. 1 (default) reports
-- only the run total; >1 additionally emits per-segment elapsed so intra-run
-- drift (e.g. error logging slowing down as logger_logs fills) becomes visible.
define buckets = '&5'

declare
  l_started_at        timestamp := localtimestamp;
  l_bucket_started_at timestamp := l_started_at;
  l_elapsed     interval day to second;
  l_elapsed_sec number;
  l_scope       varchar2(255) := 'perf/&run_id/&workload/worker-&worker_id';
  l_params      logger.tab_param;
  l_timer_text  varchar2(50);

  l_iterations  pls_integer := to_number('&iterations');
  l_buckets     pls_integer := greatest(to_number(nvl('&buckets', '1')), 1);
  l_bucket_size pls_integer;
  l_bucket_no   pls_integer := 0;

  procedure add_standard_params(p_iteration in pls_integer) is
  begin
    l_params.delete;
    logger.append_param(l_params, 'run_id', '&run_id');
    logger.append_param(l_params, 'workload', '&workload');
    logger.append_param(l_params, 'worker_id', '&worker_id');
    logger.append_param(l_params, 'iteration', p_iteration);
  end add_standard_params;

  function interval_to_seconds(p_interval in interval day to second) return number is
  begin
    return extract(day from p_interval) * 86400
         + extract(hour from p_interval) * 3600
         + extract(minute from p_interval) * 60
         + extract(second from p_interval);
  end interval_to_seconds;

  procedure emit_bucket(p_bucket in pls_integer) is
    l_sec number := interval_to_seconds(localtimestamp - l_bucket_started_at);
  begin
    dbms_output.put_line(
      'PERF_BUCKET run_id=&run_id workload=&workload worker=&worker_id bucket=' ||
      p_bucket || ' elapsed_seconds=' ||
      to_char(round(l_sec, 6), 'FM9999990D000000', 'NLS_NUMERIC_CHARACTERS=.,'));
    l_bucket_started_at := localtimestamp;
  end emit_bucket;
begin
  dbms_application_info.set_module(
    module_name => 'plsql-logger perf',
    action_name => '&workload/&worker_id');

  if '&workload' = 'scope_filtered' then
    logger.deny_scope(l_scope);
  end if;
  l_started_at := localtimestamp;
  l_bucket_started_at := l_started_at;
  l_bucket_size := greatest(trunc(l_iterations / l_buckets), 1);

  for i in 1..l_iterations loop
    if '&workload' in ('debug_plain', 'scope_filtered', 'suppressed') then
      logger.log('perf debug ' || i, l_scope);

    elsif '&workload' = 'info_params' then
      add_standard_params(i);
      logger.log_information('perf info params ' || i, l_scope, p_params => l_params);

    elsif '&workload' = 'error_stack' then
      add_standard_params(i);
      begin
        raise_application_error(-20001, 'perf synthetic error ' || i);
      exception
        when others then
          logger.log_error('perf error ' || i, l_scope, p_params => l_params);
      end;

    elsif '&workload' = 'timer_no_table' then
      logger.time_start('perf_timer_&worker_id', p_log_in_table => false);
      l_timer_text := logger.time_stop('perf_timer_&worker_id', p_log_in_table => false);

    elsif '&workload' = 'mixed_write' then
      add_standard_params(i);
      logger.log('perf debug ' || i, l_scope, p_params => l_params);
      logger.log_information('perf info ' || i, l_scope, p_params => l_params);

      if mod(i, 10) = 0 then
        logger.log_warning('perf warning ' || i, l_scope, p_params => l_params);
      end if;

      if mod(i, 25) = 0 then
        begin
          raise_application_error(-20001, 'perf synthetic error ' || i);
        exception
          when others then
            logger.log_error('perf error ' || i, l_scope, p_params => l_params);
        end;
      end if;

      logger.time_start('perf_timer_&worker_id', p_log_in_table => false);
      l_timer_text := logger.time_stop('perf_timer_&worker_id', p_log_in_table => false);

    else
      raise_application_error(-20000, 'Unknown performance workload: &workload');
    end if;

    -- Close a bucket on each segment boundary. The final segment is flushed
    -- after the loop; only open a new boundary while at least one more full
    -- bucket remains, so the trailing bucket absorbs any indivisible remainder
    -- instead of producing a tiny, drift-distorting final segment.
    if l_buckets > 1 and mod(i, l_bucket_size) = 0 and (l_iterations - i) >= l_bucket_size then
      l_bucket_no := l_bucket_no + 1;
      emit_bucket(l_bucket_no);
    end if;
  end loop;

  if l_buckets > 1 then
    emit_bucket(l_bucket_no + 1);
  end if;

  l_elapsed := localtimestamp - l_started_at;
  if '&workload' = 'scope_filtered' then
    logger.clear_scope_filters;
  end if;
  l_elapsed_sec := interval_to_seconds(l_elapsed);

  dbms_output.put_line(
    'PERF_WORKER_RESULT run_id=&run_id workload=&workload worker=&worker_id iterations=&iterations elapsed_seconds=' ||
    to_char(round(l_elapsed_sec, 6), 'FM9999990D000000', 'NLS_NUMERIC_CHARACTERS=.,'));
end;
/

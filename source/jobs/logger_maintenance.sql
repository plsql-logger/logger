-- Run after validation so both jobs can call the package.
declare
  l_can_create pls_integer;

  procedure ensure_job(p_name varchar2, p_call varchar2, p_interval varchar2,
                       p_start timestamp with time zone) is
    l_exists pls_integer;
  begin
    select count(*) into l_exists from user_scheduler_jobs where job_name = p_name;
    if l_exists > 0 then
      dbms_output.put_line('Keeping existing job ' || p_name);
    elsif l_can_create = 0 then
      dbms_output.put_line('Warning: no CREATE JOB. Schedule ' || p_call || ' externally.');
    else
      -- Resolve the Scheduler API only when creating a job.
      execute immediate q'[
        begin
          dbms_scheduler.create_job(
            job_name => :name, job_type => 'PLSQL_BLOCK', job_action => :action,
            start_date => :first_start, repeat_interval => :interval_text, enabled => true);
        end;]'
        using p_name, 'begin ' || p_call || '; end;', p_start, p_interval;
    end if;
  end;
begin
  select count(*) into l_can_create
    from session_privs where privilege in ('CREATE JOB', 'CREATE ANY JOB');

  ensure_job('LOGGER_PURGE_JOB', 'logger.purge', 'FREQ=DAILY; BYHOUR=1',
             systimestamp + interval '1' day);
  ensure_job('LOGGER_UNSET_PREFS_BY_CLIENT', 'logger.unset_client_level', 'FREQ=HOURLY', systimestamp);
end;
/

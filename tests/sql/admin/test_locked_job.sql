-- The owner session has exited. Verify the one-time probe in this PDB before locking.
declare
  owner_name constant varchar2(128) := '&1';
  job constant varchar2(160) := owner_name || '.LOGGER_PURGE_JOB';
  deadline timestamp with time zone;
  n number;
  runs number;
  failures number;
  account varchar2(32);
begin
  select account_status into account from dba_users
    where username = owner_name and oracle_maintained = 'N' and common = 'NO';
  select count(*) into n from &1..logger_logs where text = '&2';
  if account <> 'OPEN' or n <> 1 then raise_application_error(-20101, 'Unexpected owner or missing probe'); end if;
  execute immediate 'alter user ' || dbms_assert.enquote_name(owner_name) || ' account lock';
  begin
    dbms_scheduler.enable(job);
    deadline := systimestamp + interval '90' second;
    loop
      select run_count, failure_count into runs, failures from dba_scheduler_jobs
       where owner = owner_name and job_name = 'LOGGER_PURGE_JOB';
      if failures > 0 then raise_application_error(-20101, 'Purge job failed'); end if;
      -- Enabling can reset RUN_COUNT. Only a new purge can remove this marker.
      select count(*) into n from &1..logger_logs where text = '&2';
      exit when runs > 0 and n = 0;
      if systimestamp >= deadline then raise_application_error(-20101, 'Purge job timed out'); end if;
      dbms_session.sleep(1);
    end loop;
    dbms_scheduler.disable(job);
    select account_status into account from dba_users where username = owner_name;
    select count(*) into n from &1..logger_logs where text = '&2';
    if account <> 'LOCKED' or n <> 0 then raise_application_error(-20101, 'Locked-owner purge failed'); end if;
  exception when others then
    execute immediate 'alter user ' || dbms_assert.enquote_name(owner_name) || ' account unlock';
    raise;
  end;
  execute immediate 'alter user ' || dbms_assert.enquote_name(owner_name) || ' account unlock';
end;
/

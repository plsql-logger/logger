-- Check the untouched schedule before accelerating this disposable job.
declare
  n number;
begin
  select count(*) into n from user_scheduler_jobs
   where job_name = 'LOGGER_PURGE_JOB' and enabled = 'TRUE'
     and repeat_interval = 'FREQ=DAILY; BYHOUR=1'
     and run_count = 0 and failure_count = 0
     and start_date > systimestamp and next_run_date >= start_date;
  if n <> 1 then raise_application_error(-20101, 'Expected a fresh, unrun purge job'); end if;
  dbms_scheduler.disable('LOGGER_PURGE_JOB');
  dbms_scheduler.set_attribute('LOGGER_PURGE_JOB', 'repeat_interval', 'FREQ=SECONDLY;INTERVAL=10');
  dbms_scheduler.set_attribute('LOGGER_PURGE_JOB', 'start_date', systimestamp);
  insert into logger_logs(id,logger_level,text,time_stamp)
    values (logger_logs_seq.nextval,16,'&1',sys_extract_utc(systimestamp) - interval '30' day);
  commit;
end;
/

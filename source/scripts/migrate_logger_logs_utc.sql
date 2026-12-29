-- Optional, one-time conversion in a dedicated owner session. Stop writers
-- and maintenance first. See docs/upgrade.md before choosing the cutoff.
-- @scripts/migrate_logger_logs_utc.sql Europe/Berlin 12345 PREVIEW
-- @scripts/migrate_logger_logs_utc.sql Europe/Berlin 12345 APPLY
-- Review and COMMIT or ROLLBACK explicitly before installing or exiting.
-- Repeating APPLY converts the same timestamps twice.
set serveroutput on
set autocommit off

declare
  l_zone constant varchar2(64) := trim('&1');
  l_id_text constant varchar2(40) := trim('&2');
  l_mode constant varchar2(12) := upper(trim('&3'));
  l_max_id number;
  l_count number;
  l_invalid number;
  l_first timestamp;
  l_last timestamp;
begin
  if l_zone is null or l_id_text is null or not regexp_like(l_id_text, '^[0-9]{1,38}$')
     or l_mode is null or l_mode not in ('PREVIEW', 'APPLY') then
    raise_application_error(-20001, 'Expected source time zone, last legacy ID and PREVIEW or APPLY');
  end if;
  l_max_id := to_number(l_id_text);

  -- Refuse local times that never existed in the zone. They indicate a wrong
  -- zone. Oracle reads the repeated autumn hour as standard time by default.
  select count(*), min(utc_ts), max(utc_ts),
         count(case when cast(from_tz(utc_ts, 'UTC') at time zone (l_zone) as timestamp)
                         <> time_stamp then 1 end)
    into l_count, l_first, l_last, l_invalid
    from (select time_stamp, sys_extract_utc(from_tz(time_stamp, l_zone)) utc_ts
            from logger_logs where id <= l_max_id);

  if l_invalid > 0 then
    raise_application_error(-20002, 'Invalid local timestamps in source zone. No rows converted.');
  end if;
  dbms_output.put_line(l_mode || ': ' || l_count || ' rows through ID ' || l_max_id ||
                       ' from ' || l_zone || ' to UTC');
  if l_count > 0 then
    dbms_output.put_line('UTC range: ' || to_char(l_first, 'YYYY-MM-DD HH24:MI:SS.FF6') ||
                         ' to ' || to_char(l_last, 'YYYY-MM-DD HH24:MI:SS.FF6'));
  end if;

  if l_mode = 'APPLY' then
    update logger_logs
       set time_stamp = sys_extract_utc(from_tz(time_stamp, l_zone))
     where id <= l_max_id;
    dbms_output.put_line(sql%rowcount || ' rows updated. Review, then COMMIT or ROLLBACK.');
  end if;
end;
/

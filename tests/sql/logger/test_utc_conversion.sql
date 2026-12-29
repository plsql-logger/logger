-- Run after check_legacy_history.sql in a dedicated test session.
define migration = '&1'
define test_zone = '&2'
@@check_legacy_history.sql
-- The repeated autumn hour converts as standard time.
insert into logger_logs (id, logger_level, text, time_stamp)
select min(id) - 1, 2, 'legacy overlap', timestamp '2023-10-29 02:30:00' from logger_logs;
column cutoff new_value cutoff
select max(id) cutoff from logger_logs where text in ('legacy winter', 'legacy summer');
variable new_id number
variable new_ts varchar2(32)
begin
  select id, to_char(time_stamp, 'YYYYMMDDHH24MISSFF6') into :new_id, :new_ts
    from logger_logs where id = (select min(id) from logger_logs where id > &cutoff);
end;
/
@"&migration" &test_zone &cutoff PREVIEW
@@check_legacy_history.sql
@"&migration" &test_zone &cutoff APPLY
declare
  n number;
begin
  select count(*) into n from logger_logs
   where (text = 'legacy winter' and time_stamp = timestamp '2024-01-15 11:34:56.123456')
      or (text = 'legacy summer' and time_stamp =
          case '&test_zone' when 'Europe/Berlin' then timestamp '2024-07-15 10:34:56.654321'
                            when '+01:00' then timestamp '2024-07-15 11:34:56.654321' end)
      or (text = 'legacy overlap' and time_stamp = timestamp '2023-10-29 01:30:00')
      or (id = :new_id and to_char(time_stamp, 'YYYYMMDDHH24MISSFF6') = :new_ts);
  if n <> 4 then raise_application_error(-20003, 'Wrong UTC conversion or cutoff'); end if;
end;
/
rollback;
@@check_legacy_history.sql

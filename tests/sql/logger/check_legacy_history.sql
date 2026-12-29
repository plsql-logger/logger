declare
  n number;
begin
  select count(*) into n from logger_logs
   where (text = 'legacy winter' and time_stamp = timestamp '2024-01-15 12:34:56.123456' and scn = 12345678901234)
      or (text = 'legacy summer' and time_stamp = timestamp '2024-07-15 12:34:56.654321' and scn is null);
  if n <> 2 then raise_application_error(-20001, 'Legacy timestamps or SCNs changed'); end if;

  select count(*) into n from logger_logs
   where text in ('legacy winter', 'legacy summer') and error_code is null;
  if n <> 2 then raise_application_error(-20003, 'Unexpected legacy error codes'); end if;

  select count(*) into n from user_col_comments c join user_tab_comments t using (table_name)
   where table_name = 'LOGGER_LOGS' and column_name = 'TIME_STAMP'
     and c.comments = 'Customer timestamp comment' and t.comments = 'Customer table comment';
  if n <> 1 then raise_application_error(-20002, 'Customer comments changed'); end if;
end;
/

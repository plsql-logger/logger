create or replace view logger_logs_terse as
  select scope,
         id,
         logger_level,
         substr(logger.date_text_format(
           cast(time_stamp as date),
           cast(sys_extract_utc(systimestamp) as date)),1,20) time_ago,
         substr(text,1,200) text
    from logger_logs
   where time_stamp > sys_extract_utc(systimestamp) - interval '5' minute
   order by id asc
/

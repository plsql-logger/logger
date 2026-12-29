create or replace force view logger_logs_60_min as
  select /*+ qb_name(logger_logs_60_min) */
    ll.scope,
    ll.id,
    ll.logger_level,
    ll.text,
    cast(from_tz(ll.time_stamp, 'UTC') at time zone to_char(systimestamp, 'TZH:TZM') as timestamp) as time_stamp,
    ll.time_stamp as time_stamp_utc,
    ll.module,
    ll.action,
    ll.user_name,
    ll.client_identifier,
    ll.call_stack,
    ll.unit_name,
    ll.line_no,
    ll.scn,
    ll.extra,
    ll.sid,
    ll.client_info,
    ll.ref_id,
    ll.error_code
  from logger_logs ll
  where 1=1
    and ll.time_stamp > sys_extract_utc(systimestamp) - interval '60' minute
/

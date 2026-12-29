-- Initial table script built from 1.4.0
declare
  l_count pls_integer;
begin

  -- Create Table
  select count(1)
  into l_count
  from user_tables
  where table_name = 'LOGGER_LOGS_APEX_ITEMS';

  if l_count = 0 then
    -- See LOGGER_LOGS.EXTRA for the reason to cache.
    execute immediate '
create table logger_logs_apex_items(
    id        number not null,
    log_id          number not null,
    app_session     number not null,
    item_name       varchar2(1000) not null,
    item_value      clob,
    constraint logger_logs_apx_itms_pk primary key (id) enable,
    constraint logger_logs_apx_itms_fk foreign key (log_id) references logger_logs(id) ON DELETE CASCADE
)
lob (item_value) store as (cache logging)
    ';
  end if;

end;
/

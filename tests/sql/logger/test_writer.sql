-- A fresh consumer with synonyms and package EXECUTE only.
declare
  l_id number;
  l_count number;
  procedure expect_no_read(p_table varchar2) is
  begin
    execute immediate 'select count(*) from ' || p_table || ' where 1=0' into l_count;
    raise_application_error(-20153, 'unexpected read on ' || p_table);
  exception when others then
    if sqlcode not in (-942, -1031) then raise; end if;
  end;
begin
  -- Both the new installation and the stock 3.1.1 fixture default to TRUE.
  if nvl(logger.get_pref('PROTECT_ADMIN_PROCS'),'missing') <> 'TRUE' then
    raise_application_error(-20155, 'expected protected installation');
  end if;
  l_id := logger.log('writer probe');
  if l_id is null then raise_application_error(-20154, 'writer could not log'); end if;
  expect_no_read('logger_logs');
  expect_no_read('logger_logs_5_min');
  expect_no_read('logger_logs_60_min');
  expect_no_read('logger_logs_terse');
  expect_no_read('logger_prefs');
  expect_no_read('logger_prefs_by_client_id');
  expect_no_read('logger_logs_apex_items');
  dbms_output.put_line('Writer isolation passed');
end;
/

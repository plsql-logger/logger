-- Dedicated regular owner. Run once per setting in a fresh session.
alter session set nls_numeric_characters = '&1';
@@test_status.sql
@@test_session.sql
@@test_failure_isolation.sql
@@test_required_prefs.sql
declare
  n number;
begin
  select count(*) into n from user_objects where status = 'INVALID';
  if n <> 0 then raise_application_error(-20100, 'Invalid objects after regression checks: ' || n); end if;
end;
/

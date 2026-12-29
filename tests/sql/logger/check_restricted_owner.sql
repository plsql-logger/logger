-- A role can supply a privilege even after revoking the direct grant.
declare
  n number;
begin
  select count(*) into n from session_privs
   where privilege in ('CREATE JOB', 'CREATE ANY JOB', 'CREATE ANY CONTEXT');
  if n <> 0 then
    raise_application_error(-20193, 'Fresh owner has optional job or context privileges');
  end if;
end;
/

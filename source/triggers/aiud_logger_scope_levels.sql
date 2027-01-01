-- Gives every rule set its own revision, also after direct DML. Sessions read
-- it with the global level and reload their rules when it differs.
create or replace trigger aiud_logger_scope_levels
  after insert or update or delete on logger_scope_levels
declare
  l_row rowid;
  l_rules pls_integer;
  l_revision logger_prefs.scope_revision%type := 0;
begin
  -- Serialize writers first. Only then does the count see all other changes.
  begin
    select rowid into l_row from logger_prefs
     where pref_type = 'LOGGER' and pref_name = 'LEVEL'
       and pref_type collate binary = 'LOGGER' and pref_name collate binary = 'LEVEL'
       for update;
  exception when no_data_found then
    raise_application_error(-20000, 'Scope levels need a global level. Call logger.set_level first.');
  end;
  select count(*) into l_rules from logger_scope_levels where rownum = 1;
  -- A counter could repeat a number after a rollback. The sequence cannot.
  if l_rules > 0 then
    l_revision := logger_logs_seq.nextval;
  end if;
  update logger_prefs set scope_revision = l_revision where rowid = l_row;
end;
/

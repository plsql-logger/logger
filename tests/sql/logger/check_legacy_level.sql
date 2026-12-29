-- The upgrade keeps the global and client levels. Then restore the test level.
declare
  l_level logger_prefs.pref_value%type := logger.get_pref('LEVEL');
  l_client logger_prefs_by_client_id.logger_level%type;
begin
  select max(logger_level) into l_client from logger_prefs_by_client_id where client_id = 'upgrade_probe';
  logger.set_level('DEBUG');
  logger.unset_client_level('upgrade_probe');
  if nvl(l_level, '?') <> 'ERROR' or nvl(l_client, '?') <> 'OFF' then
    raise_application_error(-20173, 'expected ERROR and OFF, found ' || l_level || ' and ' || l_client);
  end if;
end;
/

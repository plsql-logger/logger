prompt
prompt *************************************************
prompt Now executing LOGGER.STATUS...
prompt

begin
  logger.status;
end;
/

prompt *************************************************
begin
  logger.log_permanent('Logger version '||logger.get_pref('LOGGER_VERSION')||' installed.');
end;
/

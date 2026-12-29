-- Post installation configuration tasks

PROMPT Calling validate_logger (logger_configure + full recompile + validity check)
begin
  validate_logger;
end;
/


-- Write the retained or seeded level through the API.
PROMPT Setting Logger Level
declare
  l_current_level logger_prefs.pref_value%type;
begin

  select pref_value
  into l_current_level
  from logger_prefs
  where 1=1
    and pref_type = logger.g_pref_type_logger
    and pref_name = 'LEVEL';

  -- Note: Probably not necessary but pre 1.4.0 code had this in place
  logger.set_level(l_current_level);
end;
/

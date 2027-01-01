-- Note: this trigger fires on INSERT and UPDATE only, not DELETE.
-- DELETEs on logger_prefs are intentionally unguarded: del_pref handles
-- permission checks in PL/SQL and the install/test scripts rely on direct DELETEs.
-- SCOPE_REVISION is left out because AIUD_LOGGER_SCOPE_LEVELS maintains it.
create or replace trigger biu_logger_prefs
  before insert or update of pref_type, pref_name, pref_value, history_size on logger_prefs
  for each row
declare
  l_rules pls_integer;

  function is_numeric_logger_pref_name(p_pref_name in logger_prefs.pref_name%type)
    return boolean
  as
    -- Keep this list in sync with source/packages/logger.pkb.
    gc_numeric_pref_names constant sys.odcivarchar2list := sys.odcivarchar2list(
      'PREF_BY_CLIENT_ID_EXPIRE_HOURS',
      'PURGE_AFTER_DAYS',
      'PURGE_AFTER_DAYS_APEX',
      'PURGE_AFTER_DAYS_DEBUG',
      'PURGE_AFTER_DAYS_ERROR',
      'PURGE_AFTER_DAYS_INFORMATION',
      'PURGE_AFTER_DAYS_SYS_CONTEXT',
      'PURGE_AFTER_DAYS_TIMING',
      'PURGE_AFTER_DAYS_WARNING'
    );
  begin
    for i in 1 .. gc_numeric_pref_names.count loop
      if p_pref_name = gc_numeric_pref_names(i) then
        return true;
      end if;
    end loop;

    return false;
  end is_numeric_logger_pref_name;
begin
  $if $$logger_no_op_install $then
    null;
  $else
    -- Route preference writes through logger.set_pref.
    if not logger.can_update_logger_prefs then
      raise_application_error(-20001, 'Can not update logger_prefs directly. Use logger.set_pref instead.');
    end if;

    :new.pref_name := upper(:new.pref_name);
    :new.pref_type := upper(:new.pref_type);

    if :new.pref_type = logger.g_pref_type_logger
      and :new.pref_name = 'LEVEL' then
      :new.pref_value := upper(:new.pref_value);
    end if;

    if :new.pref_type = logger.g_pref_type_logger
      and :new.pref_name = 'LEVEL'
      and upper(:new.pref_value) not in (logger.g_off_name, logger.g_permanent_name, logger.g_error_name, logger.g_warning_name, logger.g_information_name, logger.g_debug_name, logger.g_timing_name, logger.g_sys_context_name, logger.g_apex_name) then
      raise_application_error(-20000, '"LEVEL" must be one of the following values: ' ||
        logger.g_off_name || ', ' || logger.g_permanent_name || ', ' || logger.g_error_name || ', ' ||
        logger.g_warning_name || ', ' || logger.g_information_name || ', ' || logger.g_debug_name || ', ' ||
        logger.g_timing_name || ', ' || logger.g_sys_context_name || ', ' || logger.g_apex_name);
    end if;

    -- A new LEVEL row must not hide existing scope rules.
    if inserting and :new.pref_type = logger.g_pref_type_logger and :new.pref_name = 'LEVEL' then
      select count(*) into l_rules from logger_scope_levels where rownum = 1;
      if l_rules > 0 then
        :new.scope_revision := logger_logs_seq.nextval;
      end if;
    end if;

    -- Allow for null to be used for Plugins, then default to NONE
    if :new.pref_type = logger.g_pref_type_logger
      and :new.pref_name like 'PLUGIN_FN%'
      and :new.pref_value is null then
      :new.pref_value := 'NONE';
    end if;

    -- Custom names belong outside the reserved LOGGER namespace.
    -- Check built-in preference names against the allowlist.
    if :new.pref_type = logger.g_pref_type_logger
      and not (
        is_numeric_logger_pref_name(:new.pref_name)
        or :new.pref_name in (
        'ERROR_HISTORY'
        ,'INCLUDE_CALL_STACK'
        ,'INSTALL_SCHEMA'
        ,'LEVEL'
        ,'LOGGER_DEBUG'
        ,'LOGGER_VERSION'
        ,'PLUGIN_FN_ERROR'
        ,'PROTECT_ADMIN_PROCS'
        ,'PURGE_MIN_LEVEL'
        )
      )
    then
      raise_application_error (-20000, 'Setting system level preferences are restricted to a set list.');
    end if;
  $end -- $$logger_no_op_install
end;
/

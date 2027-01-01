create or replace procedure validate_logger
is
  -- Note: The license is defined in the package specification of the logger package
  --
  -- validate_apex-style repair-and-verify entry point: one call brings a
  -- logger installation into a known-good state and proves it. Typical uses:
  -- after a Datapump import (compile flags still reflecting
  -- the source database) or after ad-hoc recompilations left objects invalid
  -- or running with stale PLSQL_CCFLAGS.
  --
  -- Deliberately references no logger object statically: logger_configure
  -- recompiles the logger package, which invalidates that package's static
  -- dependents while they run. Everything here goes through execute immediate
  -- or the data dictionary, so this procedure can never be invalidated by the
  -- validation it performs.
  l_invalid varchar2(4000);

  -- Oracle raises ORA-24344 if an object stays invalid. SQL*Plus shows it only
  -- as a warning, so continue and let the check below name the objects.
  procedure recompile(p_sql in varchar2) is
    e_compilation_error exception;
    pragma exception_init(e_compilation_error, -24344);
  begin
    execute immediate p_sql;
  exception when e_compilation_error then
    null;
  end recompile;
begin
  @LOGGER_VALIDATION_BLOCKS@
  -- Derive target flags and recompile the package and preference trigger.
  recompile('begin logger_configure; end;');

  -- Recompile the remaining dependents the package recompilation invalidated.
  -- The logger package itself is not touched here: a plain alter compile
  -- would replace the carefully derived PLSQL_CCFLAGS with session defaults.
  recompile(q'!alter trigger biu_logger_apex_items compile plsql_ccflags='' reuse settings!');
  recompile('alter view logger_logs_terse compile');
  recompile('alter view logger_logs_5_min compile');
  recompile('alter view logger_logs_60_min compile');

  -- A clean return guarantees a valid installation.
  select listagg(object_type || ' ' || object_name, ', ') within group (order by object_name)
  into l_invalid
  from user_objects
  where status = 'INVALID'
    and object_name in ('LOGGER', 'LOGGER_CONFIGURE', 'BIU_LOGGER_PREFS',
                        'BIU_LOGGER_APEX_ITEMS', 'LOGGER_LOGS_TERSE',
                        'LOGGER_LOGS_5_MIN', 'LOGGER_LOGS_60_MIN');
  if l_invalid is not null then
    raise_application_error(-20000,
      'validate_logger: objects still invalid after recompilation: ' || l_invalid);
  end if;

  dbms_output.put_line('Logger installation is valid.');
end validate_logger;
/

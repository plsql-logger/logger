create or replace procedure logger_configure
is
  -- Note: The license is defined in the package specification of the logger package
  --
  l_apex varchar2(50) := 'FALSE';
  tbl_not_exist exception;
  --
  l_sql varchar2(32767);
  l_variables varchar2(1000) := ' ';
  l_dummy number;
  --
  pragma exception_init(tbl_not_exist, -942);
  --
  l_pref_value logger_prefs.pref_Value%type;
  l_logger_debug boolean;
  --
  l_pref_type_logger logger_prefs.pref_type%type;
begin

  -- Check the login before any DDL, even if EXECUTE was granted manually.
  if sys_context('USERENV','SESSION_USER') <> sys_context('USERENV','CURRENT_USER') then
    raise_application_error(-20041, 'Only the Logger install schema owner may run LOGGER_CONFIGURE.');
  end if;

  -- Is APEX installed ?
  --
  begin
    execute immediate 'select 1 from apex_application_items where rownum = 1' into l_dummy;

    l_apex := 'TRUE';
  exception
    when tbl_not_exist then
      l_apex := 'FALSE';
    when no_data_found then
      l_apex := 'TRUE';
  end;

  l_variables := l_variables||'APEX:'||l_apex||',';

  -- Read the internal debug setting before compiling the package.

  -- Avoid a static dependency on the package being recompiled.
  -- A direct reference would lock the package during compilation.
  -- Read the preference namespace with dynamic SQL instead.
  -- Keep the value locally for the queries below.
  execute immediate 'begin :x := logger.g_pref_type_logger; end;' using out l_pref_type_logger;

  begin
    select pref_value into l_pref_value
    from logger_prefs
    where pref_type = upper(l_pref_type_logger) and pref_name = 'LOGGER_DEBUG';
  exception when no_data_found then
    raise_application_error(-20000, 'Missing preference LOGGER.LOGGER_DEBUG');
  end;
  l_variables := l_variables || 'LOGGER_DEBUG:' || l_pref_value||',';

  l_logger_debug := false;
  if upper(l_pref_value) = 'TRUE' then
    l_logger_debug := true;
  end if;


  -- Derive one conditional compilation flag per plugin preference.
  -- NONE disables the corresponding plugin.
  for x in (
    select
      'LOGGER_' ||
      regexp_replace(lp.pref_name, '^PLUGIN_FN_', 'PLUGIN_') || ':' ||
      decode(nvl(upper(lp.pref_value), 'NONE'), 'NONE', 'FALSE', 'TRUE') ||
      ',' var
    from logger_prefs lp
    where 1=1
      and lp.pref_type = l_pref_type_logger
      and lp.pref_name like 'PLUGIN_FN%'
  ) loop
    l_variables := l_variables || x.var;
  end loop;

  l_variables := rtrim(l_variables,',');
  if l_logger_debug then
    dbms_output.put_line('l_variables: ' || l_variables);
  end if;


  -- Compile the specification and body with the same target flags.
  l_sql := q'!alter package logger compile PLSQL_CCFLAGS='%VARIABLES%' reuse settings!';
  l_sql := replace(l_sql, '%VARIABLES%', l_variables);
  execute immediate l_sql;

  l_sql := q'!alter package logger compile body PLSQL_CCFLAGS='%VARIABLES%' reuse settings!';
  l_sql := replace(l_sql, '%VARIABLES%', l_variables);
  execute immediate l_sql;

  -- Ignore flags left in the session by the no-op installer.
  l_sql := q'!alter trigger biu_logger_prefs compile plsql_ccflags='' reuse settings!';
  execute immediate l_sql;

end logger_configure;
/

create or replace package body logger
as
  -- Note: The license is defined in the package specification of the logger package
  --
  -- Conditional Compilation variables:
  -- $$NO_OP
  --  When true, completely disables all logger DML.Also used to generate the logger_no_op.sql file
  --
  -- $$APEX
  --  Set in logger_configure.
  --  True if we can query a local synonym to wwv_flow_data to snapshot the APEX session state.
  --
  -- $$LOGGER_DEBUG
  --  Only to be used during development of logger
  --  Primarily used for dbms_output.put_line calls
  -- Internal diagnostics are independent of the application log level.
  --
  -- $$LOGGER_PLUGIN_<TYPE> : For each type of plugin
  -- logger_configure sets these flags from the plugin preferences.
  --  $$LOGGER_PLUGIN_ERROR
  --

  -- TYPES
  type rec_timer is record (
    name varchar2(255) not null := ' ',
    started timestamp);
  type tab_timer is table of rec_timer index by pls_integer;
  -- Finds a timer by name. Changing NLS_SORT and NLS_COMP breaks an array
  -- indexed by strings, so find_timer rebuilds it from the timers.
  type tab_timer_index is table of pls_integer index by varchar2(255);

  -- Only the scope procedures add normalized pattern keys. Membership
  -- determines the filter, not the boolean stored at that key.
  -- Indexed by number. Changing NLS_SORT breaks an array indexed by strings.
  type tab_scope_filter is table of logger_logs.scope%type not null index by pls_integer;

  -- Scope rules, longest scope first. Each key ends with a point.
  type rec_scope_rule is record(
    scope_key varchar2(4000),
    key_length pls_integer,
    level_number number,
    expires number);
  type tab_scope_rule is table of rec_scope_rule index by pls_integer;

  -- VARIABLES
  g_scope_rules tab_scope_rule;
  -- Revision from which g_scope_rules was loaded.
  g_scope_revision number;
  g_scope_deny tab_scope_filter;
  g_scope_allow tab_scope_filter;
  g_log_id logger_logs.id%type;
  g_timers tab_timer;
  g_timer_index tab_timer_index;
  g_excluded_items sys.odcivarchar2list := sys.odcivarchar2list();

  -- Row passed to the error plugin after a successful insert.
  g_plug_logger_log_error rec_logger_log;

  g_in_plugin_error boolean := false;
  g_plugin_strict boolean := false;
  g_last_status varchar2(30);
  g_last_error number;
  g_failures number := 0;
  g_can_update_logger_prefs boolean := false;

  -- NULL while no buffer is active. Kept here so that calls without a buffer
  -- never touch LOGGER_BUFFER.
  g_buffer_detail varchar2(6);
  -- Set if LOGGER_BUFFER itself failed, for example after a recompilation.
  g_buffer_error number;

  -- Automatic history, set centrally with ERROR_HISTORY. GET_LEVEL_NUMBER
  -- refreshes the first three values, so that other calls need no lookup.
  -- The size is 0 under a client override.
  g_history_size pls_integer := 0;
  -- Effective level, or OFF if the history does not apply.
  g_history_level number := 0;
  g_client_id varchar2(64);
  -- Size and client of the running history. NULL while none is running.
  g_history_started pls_integer;
  g_history_client varchar2(64);
  g_writing_history boolean := false;

  -- Session default for calls that omit the correlation ID.
  g_ref_id varchar2(255);

  -- CONSTANTS
  gc_line_feed constant varchar2(1) := chr(10);
  gc_date_format constant varchar2(255) := 'DD-MON-YYYY HH24:MI:SS';
  gc_timestamp_format constant varchar2(255) := gc_date_format || ':FF';
  gc_timestamp_tz_format constant varchar2(255) := gc_timestamp_format || ' TZR';
  gc_unit_name_max_bytes constant pls_integer := 255;
  -- Each call with a scope searches all rules.
  gc_max_scope_rules constant pls_integer := 32;
  -- The cached global number holds level + 1000 * (history + 10000 * revision).
  gc_level_unit constant pls_integer := 1000;
  gc_history_unit constant pls_integer := 10000;
  gc_max_history constant pls_integer := 1000;

  -- Preference names
  gc_pref_level constant logger_prefs.pref_name%type := 'LEVEL';
  gc_pref_include_call_stack constant logger_prefs.pref_name%type := 'INCLUDE_CALL_STACK';
  gc_pref_protect_admin_procs constant logger_prefs.pref_name%type := 'PROTECT_ADMIN_PROCS';
  gc_pref_error_history constant logger_prefs.pref_name%type := 'ERROR_HISTORY';
  gc_pref_install_schema constant logger_prefs.pref_name%type := 'INSTALL_SCHEMA';
  gc_pref_purge_after_days constant logger_prefs.pref_name%type := 'PURGE_AFTER_DAYS';
  gc_pref_purge_min_level constant logger_prefs.pref_name%type := 'PURGE_MIN_LEVEL';
  gc_pref_logger_version constant logger_prefs.pref_name%type := 'LOGGER_VERSION';
  gc_pref_client_id_expire_hours constant logger_prefs.pref_name%type := 'PREF_BY_CLIENT_ID_EXPIRE_HOURS';
  gc_pref_logger_debug constant logger_prefs.pref_name%type := 'LOGGER_DEBUG';
  gc_pref_plugin_fn_error constant logger_prefs.pref_name%type := 'PLUGIN_FN_ERROR';
  gc_pref_purge_after_days_debug constant logger_prefs.pref_name%type := 'PURGE_AFTER_DAYS_DEBUG';
  gc_pref_purge_after_days_info  constant logger_prefs.pref_name%type := 'PURGE_AFTER_DAYS_INFORMATION';
  gc_pref_purge_after_days_warn  constant logger_prefs.pref_name%type := 'PURGE_AFTER_DAYS_WARNING';
  gc_pref_purge_after_days_error constant logger_prefs.pref_name%type := 'PURGE_AFTER_DAYS_ERROR';
  gc_pref_purge_after_days_time  constant logger_prefs.pref_name%type := 'PURGE_AFTER_DAYS_TIMING';
  gc_pref_purge_after_days_sys   constant logger_prefs.pref_name%type := 'PURGE_AFTER_DAYS_SYS_CONTEXT';
  gc_pref_purge_after_days_apex  constant logger_prefs.pref_name%type := 'PURGE_AFTER_DAYS_APEX';

  -- *** PRIVATE ***

  -- Level validation also accepts names used only for log entries.
  function is_valid_level(p_level in varchar2)
    return boolean
  as
  begin
    return convert_level_char_to_num(p_level) >= g_off;
  end is_valid_level;

  -- List the accepted names in validation errors.
  function get_all_level_names(p_delimiter in varchar2 default ', ')
    return varchar2
  as
  begin
    return
      g_off_name || p_delimiter || g_permanent_name || p_delimiter || g_error_name || p_delimiter ||
      g_warning_name || p_delimiter || g_information_name || p_delimiter || g_debug_name || p_delimiter ||
      g_timing_name || p_delimiter || g_sys_context_name || p_delimiter || g_apex_name;
  end get_all_level_names;

  function is_integer(p_str in varchar2)
    return boolean
  as
    l_value varchar2(32767) := trim(p_str);
    l_num number;
  begin
    if l_value is null or not regexp_like(l_value, '^[+-]?[0-9]+$') then
      return false;
    end if;

    l_num := to_number(l_value);
    return true;
  exception
    when others then
      return false;
  end is_integer;

  function normalize_unit_name(p_unit_name in varchar2)
    return logger_logs.unit_name%type
  as
    -- Keep the right-hand package/subprogram portion, which is more useful
    -- diagnostically than a long owner prefix.
    l_unit_name varchar2(32767) := substr(
      p_unit_name,
      greatest(length(p_unit_name) - gc_unit_name_max_bytes + 1, 1));
  begin
    while lengthb(l_unit_name) > gc_unit_name_max_bytes loop
      l_unit_name := substr(l_unit_name, 2);
    end loop;

    return l_unit_name;
  end normalize_unit_name;

  -- With NLS_COMP=LINGUISTIC an equal comparison also accepts similar spellings.
  -- Return the exact spelling from the list, or null if nothing matches.
  function exact_spelling(p_value in varchar2, p_list in sys.odcivarchar2list)
    return varchar2
  as
  begin
    for i in 1 .. p_list.count loop
      if p_value = p_list(i) then
        return p_list(i);
      end if;
    end loop;

    return null;
  end exact_spelling;

  function numeric_logger_pref_name(p_pref_name in logger_prefs.pref_name%type)
    return varchar2
  as
  begin
    return exact_spelling(p_pref_name, sys.odcivarchar2list(
      gc_pref_client_id_expire_hours,
      gc_pref_purge_after_days,
      gc_pref_purge_after_days_debug,
      gc_pref_purge_after_days_info,
      gc_pref_purge_after_days_warn,
      gc_pref_purge_after_days_error,
      gc_pref_purge_after_days_time,
      gc_pref_purge_after_days_sys,
      gc_pref_purge_after_days_apex
    ));
  end numeric_logger_pref_name;

  function is_numeric_logger_pref_name(p_pref_name in logger_prefs.pref_name%type)
    return boolean
  as
  begin
    return numeric_logger_pref_name(p_pref_name) is not null;
  end is_numeric_logger_pref_name;

  function normalize_integer_pref(p_str in varchar2)
    return varchar2
  as
    -- Keep the parsing rules in sync with source/tables/logger_prefs.sql.
    l_value varchar2(255) := trim(p_str);
    l_integer_part varchar2(255);
    l_fraction_part varchar2(255);
    l_num number;
  begin
    -- Reject the sign before TO_NUMBER can turn -0 into zero.
    if not regexp_like(l_value, '^[+]?[0-9]+([.,][0-9]+)?$') then
      return null;
    end if;

    l_integer_part := regexp_substr(l_value, '^[+]?[0-9]+');
    l_fraction_part := regexp_substr(l_value, '[.,]([0-9]+)$', 1, 1, null, 1);
    l_num := to_number(l_integer_part);

    if l_fraction_part is not null and regexp_like(l_fraction_part, '[1-9]') then
      l_num := l_num + 1;
    end if;

    return to_char(l_num);
  end normalize_integer_pref;

  function is_valid_plugin_fn_name(p_name in varchar2)
    return boolean
  as
    l_name varchar2(32767) := p_name;
    l_dot_pos pls_integer;
    l_dots pls_integer := 0;

    function is_valid_identifier_part(p_part in varchar2)
      return boolean
    as
    begin
      return p_part is not null
        and lengthb(p_part) <= 128
        -- List the letters. A range follows NLS_SORT and misses T to Y in Estonian.
        -- 'c' refuses accented letters in every session.
        and regexp_like(upper(p_part), '^[ABCDEFGHIJKLMNOPQRSTUVWXYZ][ABCDEFGHIJKLMNOPQRSTUVWXYZ0-9_$#]*$', 'c');
    end is_valid_identifier_part;
  begin
    if l_name is null then
      return false;
    end if;

    if l_name = 'NONE' then
      return true;
    end if;

    -- procedure, package.procedure or schema.package.procedure
    loop
      l_dot_pos := instr(l_name, '.');
      exit when l_dot_pos = 0;
      l_dots := l_dots + 1;
      if l_dots > 2 or not is_valid_identifier_part(substr(l_name, 1, l_dot_pos - 1)) then
        return false;
      end if;
      l_name := substr(l_name, l_dot_pos + 1);
    end loop;

    return is_valid_identifier_part(l_name);
  end is_valid_plugin_fn_name;

  procedure assert(
    p_condition in boolean,
    p_message in varchar2)
  as
  begin
    $if $$no_op $then
      null;
    $else
      if not p_condition or p_condition is null then
        raise_application_error(-20000, p_message);
      end if;
    $end
  end assert;

  function get_param_clob(p_params in logger.tab_param)
    return clob
  as
    l_return clob;
    l_no_vars constant varchar2(255) := 'No params defined';
    l_index pls_integer;
  begin

    $if $$no_op $then
      return null;
    $else
      -- Generate line feed delimited list
      if p_params.count > 0 then
        -- Using while true ... option allows for unordered param list
        l_index := p_params.first;
        while true loop
          l_return := l_return || p_params(l_index).name || ': ' || p_params(l_index).val;

          l_index := p_params.next(l_index);

          if l_index is null then
            exit;
          else
            l_return := l_return || gc_line_feed;
          end if;

        end loop;

      else
        -- No Parameters
        l_return := l_no_vars;
      end if;

      return l_return;
    $end
  end get_param_clob;

  function set_extra_with_params(
    p_extra in logger_logs.extra%type,
    p_params in tab_param
  )
    return logger_logs.extra%type
  as
    l_extra logger_logs.extra%type;
  begin
    $if $$no_op $then
      return null;
    $else
      if p_params.count = 0 then
        return p_extra;
      else
        l_extra := p_extra || gc_line_feed || gc_line_feed || '*** Parameters ***' || gc_line_feed || gc_line_feed || get_param_clob(p_params => p_params);
      end if;

      return l_extra;
    $end

  end set_extra_with_params;

  function get_sys_context(
    p_detail_level in varchar2 default 'USER', -- ALL, NLS, USER, INSTANCE
    p_vertical in boolean default false,
    p_show_null in boolean default false)
    return clob
  is
    l_ctx clob;
    l_detail_level varchar2(20) := upper(p_detail_level);

    procedure append_ctx(p_name in varchar2)
    is
      r_pad number := 30;
      l_value varchar2(4000);

      invalid_userenv_parm exception;
      pragma exception_init(invalid_userenv_parm, -2003);

    begin
      l_value := sys_context('USERENV', p_name, 4000);

      if p_show_null or l_value is not null then
        if p_vertical then
          l_ctx := l_ctx || rpad(p_name,r_pad,' ')||': '|| l_value || gc_line_feed;
        else
          l_ctx := l_ctx || p_name||': '|| l_value ||', ';
        end if;

      end if;
    exception
      when invalid_userenv_parm then
        null;
    end append_ctx;

  begin
    $if $$no_op $then
      return null;
    $else
      if l_detail_level in ('ALL','NLS','INSTANCE') then
        append_ctx('NLS_CALENDAR');
        append_ctx('NLS_CURRENCY');
        append_ctx('NLS_DATE_FORMAT');
        append_ctx('NLS_DATE_LANGUAGE');
        append_ctx('NLS_SORT');
        append_ctx('NLS_TERRITORY');
        append_ctx('LANG');
        append_ctx('LANGUAGE');
      end if;
      if l_detail_level in ('ALL','USER') then
        append_ctx('CURRENT_SCHEMA');
        append_ctx('SESSION_USER');
        append_ctx('OS_USER');
        append_ctx('CLIENT_IDENTIFIER');
        append_ctx('CLIENT_INFO');
        append_ctx('IP_ADDRESS');
        append_ctx('HOST');
        append_ctx('TERMINAL');
      end if;

      if l_detail_level in ('ALL','USER') then
        append_ctx('AUTHENTICATED_IDENTITY');
        append_ctx('AUTHENTICATION_DATA');
        append_ctx('AUTHENTICATION_METHOD');
        append_ctx('ENTERPRISE_IDENTITY');
        append_ctx('POLICY_INVOKER');
        append_ctx('PROXY_ENTERPRISE_IDENTITY');
        append_ctx('PROXY_GLOBAL_UID');
        append_ctx('PROXY_USER');
        append_ctx('PROXY_USERID');
        append_ctx('IDENTIFICATION_TYPE');
        append_ctx('ISDBA');
      end if;

      if l_detail_level in ('ALL','INSTANCE') then
        append_ctx('DB_DOMAIN');
        append_ctx('DB_NAME');
        append_ctx('DB_UNIQUE_NAME');
        append_ctx('INSTANCE');
        append_ctx('INSTANCE_NAME');
        append_ctx('SERVER_HOST');
        append_ctx('SERVICE_NAME');
      end if;

      if l_detail_level in ('ALL') then
        append_ctx('ACTION');
        append_ctx('AUDITED_CURSORID');
        append_ctx('BG_JOB_ID');
        append_ctx('CURRENT_BIND');
        append_ctx('CURRENT_SCHEMAID');
        append_ctx('CURRENT_SQL');
        for i in 1..7 loop
          append_ctx('CURRENT_SQL' || i);
        end loop;
        append_ctx('CURRENT_SQL_LENGTH');
        append_ctx('ENTRYID');
        append_ctx('FG_JOB_ID');
        append_ctx('GLOBAL_CONTEXT_MEMORY');
        append_ctx('GLOBAL_UID');
        append_ctx('MODULE');
        append_ctx('NETWORK_PROTOCOL');
        append_ctx('SESSION_USERID');
        append_ctx('SESSIONID');
        append_ctx('SID');
        append_ctx('STATEMENTID');
      end if;

      return rtrim(l_ctx,', ');
    $end
  end get_sys_context;

  -- Check the committed value, not the result cache or the caller's snapshot.
  function committed_protection return varchar2
  is
    pragma autonomous_transaction;
    l_value logger_prefs.pref_value%type;
  begin
    select pref_value into l_value from logger_prefs
     where pref_type = g_pref_type_logger and pref_name = gc_pref_protect_admin_procs
       -- NLS_COMP=LINGUISTIC could match a custom type. The first conditions use the index.
       and pref_type collate binary = g_pref_type_logger and pref_name collate binary = gc_pref_protect_admin_procs;
    commit;
    return l_value;
  exception when no_data_found then
    commit;
    return null;
  end committed_protection;

 function admin_security_check
    return boolean
  is
    l_protect_admin_procs logger_prefs.pref_value%type;
    l_return boolean default false;
  begin
    $if $$no_op $then
      l_return := true;
    $else
      l_protect_admin_procs := committed_protection;
      if l_protect_admin_procs is null or l_protect_admin_procs <> 'FALSE' then
        if sys_context('USERENV','CURRENT_USER') = sys_context('USERENV','SESSION_USER') then
          l_return := true;
        else
          l_return := false;
          -- Only the install schema owner can change LOGGER preferences while
          -- PROTECT_ADMIN_PROCS is enabled, so do not suggest a command that
          -- the unauthorized caller cannot execute.
          raise_application_error (
            -20000,
            'You are not authorized to call this procedure. Ask the Logger install schema owner to perform this operation.');
        end if;
      else
        l_return := true;
      end if;
    $end

    return l_return;

  end admin_security_check;

  -- Retained for callers compiled against the debug specification.
  procedure save_global_context(
    p_attribute in varchar2,
    p_value in varchar2,
    p_client_id in logger_prefs_by_client_id.client_id%type default null)
  is
  begin
    null;
  end save_global_context;

  function client_pref_cached(p_client_id in logger_prefs_by_client_id.client_id%type)
    return logger_prefs_by_client_id%rowtype result_cache;

  -- Cache only the global number. A client override can expire without DML.
  -- The number also carries the revision of the scope rules and the size of the
  -- automatic history, so that calls need no second lookup. Without a LEVEL row
  -- neither applies.
  function global_level_cached return number result_cache
  is
    l_name logger_prefs.pref_value%type;
    l_revision logger_prefs.scope_revision%type;
    l_history logger_prefs.history_size%type;
  begin
    select pref_value, scope_revision, history_size
      into l_name, l_revision, l_history from logger_prefs
     where pref_type = g_pref_type_logger and pref_name = gc_pref_level
       -- NLS_COMP=LINGUISTIC could match a custom type. The first conditions use the index.
       and pref_type collate binary = g_pref_type_logger and pref_name collate binary = gc_pref_level;
    return convert_level_char_to_num(l_name) + gc_level_unit * (l_history + gc_history_unit * l_revision);
  exception when no_data_found then
    return -1;
  end global_level_cached;

  -- UTC as a number, because a formatted date would depend on the session.
  function utc_seconds(p_utc in date default cast(sys_extract_utc(systimestamp) as date)) return number
  is
  begin
    return round((p_utc - date '2000-01-01') * 86400);
  end utc_seconds;

  -- Reads the rules and their revision in one statement. An older snapshot of
  -- the caller or a concurrent change then only causes another reload.
  procedure load_scope_rules
  is
    l_rules tab_scope_rule;
    l_rule rec_scope_rule;
    l_revision number;
    l_now date := cast(sys_extract_utc(systimestamp) as date);
  begin
    for r in (
      select p.scope_revision, s.scope, s.logger_level, s.expires_utc
        from logger_prefs p left join (
          -- Direct DML can exceed the limit.
          select scope, logger_level, expires_utc from logger_scope_levels
           where expires_utc is null or expires_utc > l_now
           order by expires_utc desc nulls first, scope
           fetch first gc_max_scope_rules rows only) s on 1 = 1
       where p.pref_type = g_pref_type_logger and p.pref_name = gc_pref_level
         and p.pref_type collate binary = g_pref_type_logger and p.pref_name collate binary = gc_pref_level
       order by length(s.scope) desc
    ) loop
      l_revision := r.scope_revision;
      if r.scope is not null then
        l_rule.scope_key := r.scope || '.';
        l_rule.key_length := length(l_rule.scope_key);
        l_rule.level_number := convert_level_char_to_num(r.logger_level);
        l_rule.expires := nvl(utc_seconds(r.expires_utc), 0);
        l_rules(l_rules.count + 1) := l_rule;
      end if;
    end loop;
    -- An aborted copy must not look current.
    g_scope_revision := null;
    g_scope_rules := l_rules;
    g_scope_revision := l_revision;
  end load_scope_rules;

  -- Level of the longest active rule, or NULL.
  function get_scope_level(p_scope in varchar2) return number
  is
    l_key varchar2(32767);
  begin
    l_key := substr(lower(p_scope), 1, 1001) || '.';
    for i in 1 .. g_scope_rules.count loop
      if substr(l_key, 1, g_scope_rules(i).key_length) = g_scope_rules(i).scope_key
         -- NLS_COMP=LINGUISTIC could match a similar name. Confirm hits only.
         and utl_raw.cast_to_raw(substr(l_key, 1, g_scope_rules(i).key_length)) =
             utl_raw.cast_to_raw(g_scope_rules(i).scope_key) then
        if g_scope_rules(i).expires = 0 or g_scope_rules(i).expires > utc_seconds then
          return g_scope_rules(i).level_number;
        end if;
        -- Expiry leaves the revision unchanged. Reload once without this rule.
        g_scope_revision := null;
      end if;
    end loop;
    return null;
  end get_scope_level;

  function get_client_level(p_client_id in logger_prefs_by_client_id.client_id%type) return number
  is
    l_client logger_prefs_by_client_id%rowtype := client_pref_cached(p_client_id);
  begin
    if l_client.expiry_date > sysdate then
      return convert_level_char_to_num(l_client.logger_level);
    end if;
    return null;
  end get_client_level;

  function on_call_stack(p_subprogram in varchar2) return boolean is
  begin
    for l_i in 1 .. utl_call_stack.dynamic_depth loop
      if utl_call_stack.concatenate_subprogram(utl_call_stack.subprogram(l_i)) = p_subprogram then
        return true;
      end if;
    end loop;
    return false;
  end on_call_stack;

  -- A cancelled call skips every handler and leaves the flag set. Trust it only
  -- while the plugin is really on the call stack.
  function in_plugin return boolean is
  begin
    if g_in_plugin_error and not on_call_stack('LOGGER.RUN_PLUGIN') then
      g_in_plugin_error := false;
    end if;
    return g_in_plugin_error;
  end in_plugin;

  $if $$no_op $then
  $else
  procedure stop_history is
  begin
    if g_history_started is not null then
      g_history_started := null;
      logger_buffer.stop_capture;
    end if;
  exception
    when others then
      -- A recompilation has already discarded the history.
      null;
  end stop_history;

  -- A trigger on LOGGER_LOGS can log as well. Until the history is written, its
  -- calls must not change it. A cancelled write leaves entries of an old error.
  function writing_history return boolean is
  begin
    if g_writing_history and not on_call_stack('LOGGER.WRITE_HISTORY') then
      g_writing_history := false;
      stop_history;
    end if;
    return g_writing_history;
  end writing_history;

  -- Applies changed settings to a running history. Every call that reads the
  -- level gets here, whether Logger stores it or not. Another client identifier
  -- usually means another request of a pool.
  procedure sync_history is
  begin
    if writing_history then
      return;
    end if;
    if g_history_size = 0
       or (g_history_client is null and g_client_id is not null)
       or (g_history_client is not null and g_client_id is null)
       or utl_raw.cast_to_raw(g_history_client) <> utl_raw.cast_to_raw(g_client_id) then
      stop_history;
    elsif g_history_started <> g_history_size then
      logger_buffer.resize(g_history_size);
      g_history_started := g_history_size;
    end if;
  exception
    when others then
      g_history_started := null;
  end sync_history;
  $end

  -- Active client override, then the longest matching scope rule, then global.
  -- OFF is a level like any other.
  function get_level_number(p_scope in logger_logs.scope%type default null) return number
  is
    l_client_id logger_prefs_by_client_id.client_id%type;
    l_level number;
    l_settings number;
    l_revision number;
  begin
    $if $$no_op $then
      return g_off;
    $else
      l_client_id := sys_context('userenv', 'client_identifier');
      g_client_id := l_client_id;
      if l_client_id is not null then
        l_level := get_client_level(l_client_id);
        if l_level is not null then
          -- The client level states explicitly what to keep.
          g_history_size := 0;
          if g_history_started is not null then
            sync_history;
          end if;
          return l_level;
        end if;
      end if;

      l_level := global_level_cached;
      -- An unknown global level is -1.
      if l_level < gc_level_unit - 1 then
        g_history_size := 0;
        if g_history_started is not null then
          sync_history;
        end if;
        return l_level;
      end if;
      l_settings := round(l_level / gc_level_unit);
      l_level := l_level - l_settings * gc_level_unit;
      l_revision := trunc(l_settings / gc_history_unit);
      g_history_size := l_settings - l_revision * gc_history_unit;
      if g_history_started is not null then
        sync_history;
      end if;
      if p_scope is not null and l_revision > 0 then
        if g_scope_revision is null or g_scope_revision <> l_revision then
          load_scope_rules;
        end if;
        if g_scope_rules.count > 0 then
          l_level := nvl(get_scope_level(p_scope), l_level);
        end if;
      end if;
      g_history_level := l_level;
      return l_level;
    $end
  end get_level_number;

  function include_call_stack return boolean
  is
  begin
    $if $$no_op $then
      return false;
    $else
      return nvl(get_pref(gc_pref_include_call_stack), 'FALSE') = 'TRUE';
    $end
  end include_call_stack;

  function date_text_format_base (
    p_date_start in date,
    p_date_stop  in date)
  return varchar2
  as
    l_seconds number;
    l_amount number;
    l_unit varchar2(6);
    l_text varchar2(30);
  begin
    $if $$no_op $then
      return null;
    $else
      if p_date_start is null or p_date_stop is null then return null; end if;
      -- DATE has whole-second resolution. Classify before rounding the display.
      l_seconds := round(abs(p_date_stop - p_date_start) * 86400);
      case
        when l_seconds < 60 then
          l_amount := l_seconds;
          l_unit := 'second';
        when l_seconds < 3600 then
          l_amount := round(l_seconds / 60);
          l_unit := 'minute';
        when l_seconds < 86400 then
          l_amount := round(l_seconds / 3600);
          l_unit := 'hour';
        when l_seconds < 14 * 86400 then
          l_amount := trunc(l_seconds / 86400);
          l_unit := 'day';
        when l_seconds < 60 * 86400 then
          l_amount := trunc(l_seconds / (7 * 86400));
          l_unit := 'week';
        when l_seconds < 365 * 86400 then
          l_amount := round(abs(months_between(p_date_stop, p_date_start)));
          l_unit := 'month';
        else
          l_amount := round(abs(months_between(p_date_stop, p_date_start)) / 12, 1);
          l_unit := 'year';
      end case;
      l_text := l_amount || ' ' || l_unit || case when l_amount <> 1 then 's' end;
      return case when p_date_start > p_date_stop then 'in ' || l_text else l_text || ' ago' end;
    $end
  end date_text_format_base;

  -- DBMS_PREPROCESSOR resolves $$plsql_unit_owner in the build schema.
  -- No-op callers never inspect the stack, so omit both private helpers.
  $if $$no_op is null or not $$no_op $then
  function get_package_name(p_unit_name in varchar2) return varchar2 is
  begin
    return substr(p_unit_name, 1, instr(p_unit_name, '.') - 1);
  end get_package_name;

  function find_first_external_depth_from_bottom return pls_integer is
    l_level pls_integer := 2;
    l_current_unit varchar2(257);
    l_log_package_name constant varchar2(257) := $$plsql_unit_owner || '.' || $$plsql_unit;
  begin
    l_current_unit := utl_call_stack.owner(l_level) || '.' ||
      get_package_name(utl_call_stack.concatenate_subprogram(utl_call_stack.subprogram(l_level)));
    while l_level < utl_call_stack.dynamic_depth and l_current_unit = l_log_package_name loop
      l_level := l_level + 1;
      l_current_unit := utl_call_stack.owner(l_level) || '.' ||
        get_package_name(utl_call_stack.concatenate_subprogram(utl_call_stack.subprogram(l_level)));
    end loop;

    return utl_call_stack.dynamic_depth - l_level;
  end find_first_external_depth_from_bottom;
  $end

  procedure get_debug_info(
    o_unit out varchar2,
    o_lineno out varchar2,
    p_depth_from_bottom in pls_integer default null)
  as
    l_level pls_integer;
  begin
    $if $$no_op $then
      null;
    $else
      if p_depth_from_bottom is null then
        l_level := utl_call_stack.dynamic_depth - find_first_external_depth_from_bottom;
      else
        l_level := utl_call_stack.dynamic_depth - p_depth_from_bottom;
      end if;
      o_unit := utl_call_stack.owner(l_level) || '.' ||
        utl_call_stack.concatenate_subprogram(utl_call_stack.subprogram(l_level));
      o_lineno := to_char(utl_call_stack.unit_line(l_level));
    $end
  end get_debug_info;

  -- Formats the live call stack from the first external (non-logger) frame
  -- down to the bottom. Replaces DBMS_UTILITY.FORMAT_CALL_STACK, which
  -- required trimming a fixed number of header lines to strip logger's own
  -- frames -- fragile if the logger package's internal call depth changed.
  function format_current_call_stack(
    p_depth_from_bottom in pls_integer default null)
    return varchar2
  is
    l_level pls_integer;
    l_result varchar2(32767);
    l_piece varchar2(4000);
    l_result_len pls_integer;
  begin
    $if $$no_op $then
      return null;
    $else
      if p_depth_from_bottom is null then
        l_level := utl_call_stack.dynamic_depth - find_first_external_depth_from_bottom;
      else
        l_level := utl_call_stack.dynamic_depth - p_depth_from_bottom;
      end if;
      for l_i in l_level .. utl_call_stack.dynamic_depth loop
        l_result_len := nvl(lengthb(l_result), 0);
        exit when l_result_len >= 4000;
        l_piece :=
          utl_call_stack.owner(l_i) || '.' ||
          utl_call_stack.concatenate_subprogram(utl_call_stack.subprogram(l_i)) ||
          ' (line ' || utl_call_stack.unit_line(l_i) || ')' || chr(10);
        if l_result_len + lengthb(l_piece) > 4000 then
          l_result := l_result || substrb(l_piece, 1, 4000 - l_result_len);
          exit;
        end if;
        l_result := l_result || l_piece;
      end loop;
      return substrb(l_result, 1, 4000);
    $end
  end format_current_call_stack;

  function last_log_id return logger_logs.id%type is
  begin
    return g_log_id;
  end last_log_id;

  function last_log_status return varchar2 is
  begin
    return g_last_status;
  end last_log_status;

  function last_log_error_code return number is
  begin
    return g_last_error;
  end last_log_error_code;

  function log_failure_count return number is
  begin
    return g_failures;
  end log_failure_count;

  procedure set_plugin_strict(p_enabled in boolean) is
  begin
    g_plugin_strict := p_enabled;
  end set_plugin_strict;

  procedure begin_log is
  begin
    g_log_id := null;
    g_last_status := 'SKIPPED';
    g_last_error := null;
  end begin_log;

  procedure mark_stored(p_id in number) is
  begin
    g_log_id := p_id;
    g_last_status := 'STORED';
    g_last_error := null;
  end mark_stored;

  procedure mark_failure(p_status in varchar2, p_code in number, p_id in number default null) is
  begin
    g_log_id := p_id;
    g_last_status := p_status;
    g_last_error := p_code;
    g_failures := g_failures + 1;
  end mark_failure;

  -- Deny and allow lists apply only when filters are set and a scope was provided.
  function scope_allowed(p_scope in logger_logs.scope%type) return boolean
  is
    l_scope_lower logger_logs.scope%type;
  begin
    if p_scope is not null and (g_scope_deny.count > 0 or g_scope_allow.count > 0) then
      l_scope_lower := lower(p_scope);

      -- Deny list: matching scopes are never logged
      for i in 1 .. g_scope_deny.count loop
        if l_scope_lower like g_scope_deny(i) then
          return false;
        end if;
      end loop;

      -- Allow list: when non-empty, only matching scopes proceed to level check
      if g_scope_allow.count > 0 then
        for i in 1 .. g_scope_allow.count loop
          if l_scope_lower like g_scope_allow(i) then
            return true;
          end if;
        end loop;
        return false;
      end if;
    end if;
    return true;
  end scope_allowed;

  $if $$no_op $then
  $else
  -- Render a bounded selection. The full list can be far larger than the buffer.
  procedure get_buffer_params(
    p_params in tab_param,
    o_params out nocopy varchar2,
    o_truncated out nocopy boolean)
  is
    c_max_params constant pls_integer := 4;
    l_index pls_integer := p_params.first;
    l_count pls_integer := 0;
    l_pair varchar2(32767);
    l_available pls_integer;
  begin
    o_truncated := false;
    while l_index is not null loop
      l_available := logger_buffer.gc_max_params_bytes - nvl(lengthb(o_params), 0) - 1;
      if l_count = c_max_params or l_available <= 0 then
        o_truncated := true;
        exit;
      end if;
      l_pair := p_params(l_index).name || ': ';
      if nvl(lengthb(l_pair), 0) + nvl(lengthb(p_params(l_index).val), 0) > l_available then
        l_pair := substrb(l_pair || substrb(p_params(l_index).val, 1, l_available), 1, l_available);
        o_truncated := true;
      else
        l_pair := l_pair || p_params(l_index).val;
      end if;
      o_params := o_params || case when l_count > 0 then gc_line_feed end || l_pair;
      l_count := l_count + 1;
      l_index := p_params.next(l_index);
    end loop;
  end get_buffer_params;

  -- Decides once per call, captures the entry and returns whether to store it.
  -- Runs before the insert, because a strict plugin can raise afterwards.
  function capture_and_check(
    p_level in logger_logs.logger_level%type,
    p_text in varchar2,
    p_scope in logger_logs.scope%type,
    p_params in tab_param,
    p_ref_id in logger_logs.ref_id%type)
    return boolean
  is
    l_level number;
    l_params varchar2(32767);
    l_truncated boolean := false;
  begin
    if not scope_allowed(p_scope) then
      return false;
    end if;
    l_level := get_level_number(p_scope);

    if l_level > g_off and not in_plugin then
      begin
        if g_buffer_detail = 'PARAMS' then
          get_buffer_params(p_params, l_params, l_truncated);
        end if;
        logger_buffer.capture(
          p_level_number => p_level,
          p_level_name => convert_level_num_to_char(p_level),
          p_scope => p_scope,
          p_text => p_text,
          p_params => l_params,
          p_params_truncated => l_truncated,
          p_ref_id => nvl(p_ref_id, g_ref_id));
      exception
        when others then
          -- The history must never cost a log entry.
          g_buffer_detail := null;
          g_buffer_error := sqlcode;
      end;
    end if;

    return l_level >= p_level;
  end capture_and_check;

  -- Keeps a suppressed call for the next error. Runs right after OK_TO_LOG,
  -- which refreshed the settings unless a filter blocked the call.
  procedure keep_history(
    p_level in logger_logs.logger_level%type,
    p_text in varchar2,
    p_scope in logger_logs.scope%type,
    p_params in tab_param,
    p_ref_id in logger_logs.ref_id%type)
  is
    l_params varchar2(32767);
    l_truncated boolean;
  begin
    -- An explicit buffer belongs to the application.
    if g_buffer_detail is not null or not scope_allowed(p_scope) or in_plugin then
      return;
    end if;
    if g_history_size = 0 or g_history_level <= g_off or writing_history then
      return;
    end if;
    if g_history_started is null then
      logger_buffer.start_capture('PARAMS', g_history_size);
      g_history_started := g_history_size;
      g_history_client := g_client_id;
    end if;
    get_buffer_params(p_params, l_params, l_truncated);
    logger_buffer.capture(
      p_level_number => p_level,
      p_level_name => convert_level_num_to_char(p_level),
      p_scope => p_scope,
      p_text => p_text,
      p_params => l_params,
      p_params_truncated => l_truncated,
      p_ref_id => nvl(p_ref_id, g_ref_id));
  exception
    when others then
      -- The history must never affect the caller. Start again with the next call.
      g_history_started := null;
  end keep_history;

  -- Writes the kept calls as rows after the error itself is stored. They keep
  -- their own time, but have higher IDs than the error.
  procedure write_history(p_error_id in logger_logs.id%type)
  is
    pragma autonomous_transaction;
    l_entry logger_buffer.rec_entry;
    l_extra varchar2(32767);
  begin
    if g_history_started is null or g_buffer_detail is not null or in_plugin or writing_history then
      return;
    end if;
    g_writing_history := true;
    for i in 1 .. logger_buffer.entry_count loop
      -- A trigger can also end the history with RESET_SESSION or BEGIN_BUFFER.
      exit when g_history_started is null;
      logger_buffer.take_entry(l_entry);
      l_extra := 'History of log entry ' || p_error_id || gc_line_feed
        || case when l_entry.truncated then '[truncated]' || gc_line_feed end
        || case when l_entry.params is not null then
             gc_line_feed || '*** Parameters ***' || gc_line_feed || gc_line_feed || l_entry.params end;
      insert into logger_logs(
        id, logger_level, text, time_stamp, scope, module, action, user_name,
        client_identifier, extra, sid, client_info, ref_id)
      values(
        logger_logs_seq.nextval, l_entry.level_number, l_entry.text,
        l_entry.time_stamp, l_entry.scope,
        sys_context('userenv','module'), sys_context('userenv','action'),
        $if $$apex $then
        nvl(apex_application.g_user,user),
        $else
        user,
        $end
        sys_context('userenv','client_identifier'), l_extra,
        to_number(sys_context('userenv','sid')), sys_context('userenv','client_info'),
        l_entry.ref_id);
    end loop;
    commit;
    g_writing_history := false;
    -- A trigger on LOGGER_LOGS that logs changes ID and status.
    mark_stored(p_error_id);
  exception
    when others then
      rollback;
      -- The error is stored. Keep its ID and status, but count the lost history.
      g_writing_history := false;
      mark_stored(p_error_id);
      g_failures := g_failures + 1;
      g_history_started := null;
  end write_history;
  $end

  procedure persist_log(
    p_logger_level in logger_logs.logger_level%type,
    p_text in varchar2 default null, -- Not using type since want to be able to pass in 32767 characters
    p_scope in logger_logs.scope%type default null,
    p_call_stack in logger_logs.call_stack%type default null,
    p_unit_name in logger_logs.unit_name%type default null,
    p_line_no in logger_logs.line_no%type default null,
    p_extra in logger_logs.extra%type default null,
    po_id out nocopy logger_logs.id%type,
    p_ref_id in logger_logs.ref_id%type default null,
    p_error_code in number default null,
    p_capture_error in boolean default false
    )
  as
    pragma autonomous_transaction;

    l_id logger_logs.id%type;
    l_text varchar2(32767) := p_text;
    l_extra logger_logs.extra%type := p_extra;
    l_tmp_clob clob;
    $if $$logger_plugin_error $then
      l_saved rec_logger_log;
    $end

  begin
    po_id := null;
    $if $$no_op $then
      null;
    $else
      l_id := logger_logs_seq.nextval;

      if lengthb(l_text) > 4000 then -- The limit is in bytes, including for multibyte text.
        if l_extra is null then
          l_extra := l_text;
        else
          -- Append via temp clob to avoid repeated VARCHAR2-to-CLOB implicit conversion overhead
          l_tmp_clob := gc_line_feed || gc_line_feed || '*** Content moved from TEXT column ***' || gc_line_feed;
          l_extra := l_extra || l_tmp_clob;
          l_extra := l_extra || l_text;
        end if; -- l_extra is not null

        l_text := 'Text moved to EXTRA column';
      end if; -- length(l_text)

      insert into logger_logs(
        id, logger_level, text,
        time_stamp, scope, module,
        action,
        user_name,
        client_identifier,
        call_stack, unit_name, line_no,
        extra,
        sid,
        client_info,
        ref_id, error_code
        )
       values(
         l_id, p_logger_level, l_text,
         sys_extract_utc(systimestamp), lower(p_scope), sys_context('userenv','module'),
         sys_context('userenv','action'),
         $if $$apex $then
         nvl(apex_application.g_user,user),
         $else
         user,
         $end
         sys_context('userenv','client_identifier'),
         p_call_stack, upper(p_unit_name), p_line_no,
         l_extra,
         to_number(sys_context('userenv','sid')),
         sys_context('userenv','client_info'),
         nvl(p_ref_id, g_ref_id), p_error_code
         )
       $if $$logger_plugin_error $then
         -- Match REC_LOGGER_LOG order, independent of physical column order.
         returning id, logger_level, text, time_stamp, scope, module, action,
                   user_name, client_identifier, call_stack, unit_name, line_no,
                   extra, sid, client_info, ref_id, error_code
              into l_saved
       $end
       ;
       $if $$logger_plugin_error $then
         l_id := l_saved.id;
       $end
    $end -- $$NO_OP

    commit;
    po_id := l_id;
    if l_id is not null then
      mark_stored(l_id);
      $if $$logger_plugin_error $then
        -- Publish only a committed outer LOG_ERROR. Nested writes use their
        -- own local record and must leave the active callback unchanged.
        if p_capture_error and not in_plugin then
          g_plug_logger_log_error := l_saved;
        end if;
      $end
    end if;
  exception
    when others then
      mark_failure('INSERT_FAILED', sqlcode);
      rollback;
      po_id := null;
  end persist_log;

  procedure log_internal(
    p_text in varchar2,
    p_log_level in logger_logs.logger_level%type,
    p_scope in logger_logs.scope%type,
    p_extra in logger_logs.extra%type default null,
    p_include_callstack in boolean default false,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
  is
    l_proc_name varchar2(32767);
    l_lineno varchar2(100);
    l_text varchar2(32767);
    l_callstack varchar2(4000);
    l_extra logger_logs.extra%type;
    l_depth_from_bottom pls_integer;
  begin
    $if $$no_op $then
      null;
    $else
      l_text := p_text;

      if logger.include_call_stack then
        l_depth_from_bottom := find_first_external_depth_from_bottom;
        logger.get_debug_info(
          o_unit => l_proc_name,
          o_lineno => l_lineno,
          p_depth_from_bottom => l_depth_from_bottom);
        l_proc_name := normalize_unit_name(upper(l_proc_name));

        if p_include_callstack then
          l_callstack := format_current_call_stack(p_depth_from_bottom => l_depth_from_bottom);
        end if;
      end if;

      l_extra := set_extra_with_params(p_extra => p_extra, p_params => p_params);

      persist_log(
        p_unit_name => l_proc_name,
        p_scope => p_scope,
        p_logger_level => p_log_level,
        p_extra => l_extra,
        p_text => l_text,
        p_call_stack => l_callstack,
        p_line_no => l_lineno,
        p_ref_id => p_ref_id,
        po_id => g_log_id);
    $end
  end log_internal;

  procedure run_plugin(p_logger_log in logger.rec_logger_log)
  as
    l_plugin_fn logger_prefs.pref_value%type;

    l_sql varchar2(32767);
    l_params tab_param;
    l_id logger_logs.id%type;

    -- A callback cannot commit or roll back the application's transaction.
    -- Commit its own work only on normal return. Explicit plugin commits
    -- and external effects cannot be undone if a later statement fails.
    procedure invoke_plugin is
      pragma autonomous_transaction;
    begin
      execute immediate l_sql using in p_logger_log;
      commit;
    exception when others then
      rollback;
      raise;
    end invoke_plugin;

  begin
    g_in_plugin_error := true;

    $if $$logger_debug $then
      dbms_output.put_line('in run_plugin. g_in_plugin_error: ' || logger.tochar(g_in_plugin_error));
    $end

    l_plugin_fn := upper(get_pref(gc_pref_plugin_fn_error));
    if l_plugin_fn is not null and l_plugin_fn != 'NONE' then
      assert(is_valid_plugin_fn_name(l_plugin_fn),
        'Invalid plugin procedure name: ' || l_plugin_fn);
      l_sql := 'begin ' || l_plugin_fn || '(:log_record); end;';
      invoke_plugin;
    end if;

    g_in_plugin_error := false;
    mark_stored(p_logger_log.id);
  exception
    when others then
      g_in_plugin_error := false;
      -- The caller may never check the status. Leave the same row as 3.1.1.
      append_param(l_params, 'Logger.id', p_logger_log.id);
      append_param(l_params, 'Logger.logger_level', p_logger_log.logger_level);
      append_param(l_params, 'Plugin Function', l_plugin_fn);
      persist_log(
        p_error_code => sqlcode,
        p_unit_name => p_logger_log.unit_name,
        p_line_no => p_logger_log.line_no,
        p_scope => p_logger_log.scope,
        p_ref_id => p_logger_log.ref_id,
        p_logger_level => logger.g_error,
        p_text => 'Exception in plugin procedure: ' || l_plugin_fn || gc_line_feed || gc_line_feed ||
          dbms_utility.format_error_stack,
        p_call_stack => substrb(dbms_utility.format_error_stack || gc_line_feed ||
          dbms_utility.format_error_backtrace, 1, 4000),
        p_extra => set_extra_with_params(p_extra => null, p_params => l_params),
        po_id => l_id);
      raise;
  end run_plugin;

  -- **** PUBLIC ****
  procedure null_global_contexts
  is
  begin
    null;
  end null_global_contexts;

  function convert_level_char_to_num(
    p_level in varchar2)
    return number
  is
    l_level         number;
  begin
    $if $$no_op $then
      return null;
    $else
      case p_level
        when g_off_name then l_level := g_off;
        when g_permanent_name then l_level := g_permanent;
        when g_error_name then l_level := g_error;
        when g_warning_name then l_level := g_warning;
        when g_information_name then l_level := g_information;
        when g_debug_name then l_level := g_debug;
        when g_timing_name then l_level := g_timing;
        when g_sys_context_name then l_level := g_sys_context;
        when g_apex_name then l_level := g_apex;
        else l_level := -1;
      end case;
    $end

    return l_level;
  end convert_level_char_to_num;

  function convert_level_num_to_char(
    p_level in logger_logs.logger_level%type)
    return varchar2
  is
    l_return varchar2(255);
  begin
    $if $$no_op $then
      null;
    $else
      l_return :=
        case p_level
          when g_off then g_off_name
          when g_permanent then g_permanent_name
          when g_error then g_error_name
          when g_warning then g_warning_name
          when g_information then g_information_name
          when g_debug then g_debug_name
          when g_timing then g_timing_name
          when g_sys_context then g_sys_context_name
          when g_apex then g_apex_name
          else null
        end;
    $end

    return l_return;
  end convert_level_num_to_char;

  function ok_to_log(
    p_level in logger_logs.logger_level%type,
    p_scope in logger_logs.scope%type default null)
    return boolean
  is
    $if $$logger_debug $then
      l_debug_scope varchar2(30) := 'ok_to_log';
    $end

  begin
    $if $$no_op $then
      return false;
    $else

      $if $$logger_debug $then
        dbms_output.put_line(l_debug_scope || ': in function');
      $end

      -- The 3.1.1 name converter returns -1 for unknown names. Reject
      -- that sentinel, NULL and numeric gaps before either threshold check.
      pragma inline(convert_level_num_to_char, 'YES');
      if convert_level_num_to_char(p_level) is null then
        return false;
      end if;

      pragma inline(scope_allowed, 'YES');
      if not scope_allowed(p_scope) then
        return false;
      end if;

      return get_level_number(p_scope) >= p_level;
    $end
  end ok_to_log;

  function ok_to_log(
    p_level in varchar2,
    p_scope in logger_logs.scope%type default null)
    return boolean
  as
  begin
    $if $$no_op $then
      return false;
    $else
      return ok_to_log(
        p_level => convert_level_char_to_num(upper(trim(p_level))),
        p_scope => p_scope);
    $end
  end ok_to_log;

  function date_text_format (
    p_date in date,
    p_date_stop in date)
    return varchar2
  as
  begin
    $if $$no_op $then
      return null;
    $else
      return date_text_format_base(
        p_date_start => p_date   ,
        p_date_stop  => p_date_stop);
    $end
  end date_text_format;

  function get_character_codes(
    p_string        in varchar2,
    p_show_common_codes   in boolean default true)
    return varchar2
  is
    l_string  varchar2(32767);
    l_dump    varchar2(32767);
    l_return  varchar2(32767);
  begin
    -- replace tabs with ^
    l_string := replace(p_string,chr(9),'^');
    -- replace all other control characters such as carriage return / line feeds with ~
    l_string := regexp_replace(l_string,'[[:cntrl:]]','~',1,0,'m');

    select dump(p_string) into l_dump from dual;

    l_dump  := regexp_replace(l_dump,'(^.+?:)(.*)','\2',1,0); -- get everything after the :
    l_dump  := ','||l_dump||','; -- leading and trailing commas
    l_dump  := replace(l_dump,',',',,'); -- double the commas. this is for the regex.
    l_dump  := regexp_replace(l_dump,'(,)([[:digit:]]{1})(,)','\1  \2\3',1,0); -- lpad all single digit numbers out to 3
    l_dump  := regexp_replace(l_dump,'(,)([[:digit:]]{2})(,)','\1 \2\3',1,0);  -- lpad all double digit numbers out to 3
    l_dump  := ltrim(replace(l_dump,',,',','),','); -- remove the double commas
    l_dump  := lpad(' ',(5-instr(l_dump,',')),' ')||l_dump;

    -- replace every individual character with 2 spaces, itself and a comma so it lines up with the dump output
    l_string := ' '||regexp_replace(l_string,'(.){1}','  \1,',1,0);

    l_return := rtrim(l_dump,',') || chr(10) || rtrim(l_string,',');

    if p_show_common_codes then
      l_return := 'Common Codes: 10=Line Feed, 13=Carriage Return, 32=Space, 9=Tab'||chr(10) ||l_return;
    end if;

    return l_return;

  end get_character_codes;

  procedure snapshot_apex_items(
    p_log_id in logger_logs.id%type,
    p_item_type in varchar2,
    p_log_null_items in boolean)
  is
    l_app_session number;
    l_app_id number;
    l_log_null_item_yn varchar2(1);
    l_item_type varchar2(30) := upper(p_item_type);
    l_item_type_page_id number;
  begin
    $if $$no_op $then
      null;
    $else
      $if $$apex $then
        l_app_session := apex_application.g_instance;
        l_app_id := apex_application.g_flow_id;

        l_log_null_item_yn := 'N';
        if p_log_null_items then
          l_log_null_item_yn := 'Y';
        end if;

        if logger.is_integer(l_item_type) then
          l_item_type_page_id := to_number(l_item_type);
        end if;

        insert into logger_logs_apex_items(
          log_id,
          app_session,
          item_name,
          item_value
        )
        select
          p_log_id,
          l_app_session,
          ai.item_name,
          ai.item_value
        from (
          -- Application items
          select
            1 app_page_seq,
            0 page_id,
            aai.item_name,
            v(aai.item_name) item_value
          from apex_application_items aai
          where 1=1
            and aai.application_id = l_app_id
            and aai.session_state_protection = 'N'
            and l_item_type in (logger.g_apex_item_type_all, logger.g_apex_item_type_app)
          union all
          -- Application page items
          select
            2 app_page_seq,
            aapi.page_id,
            aapi.item_name,
            v(aapi.item_name) item_value
          from apex_application_page_items aapi
          where 1=1
            and aapi.application_id = l_app_id
            and (
              1=2
              or l_item_type in (logger.g_apex_item_type_all, logger.g_apex_item_type_page)
              or (l_item_type_page_id is not null and l_item_type_page_id = page_id)
            )
            -- Only known, unrestricted controls. Unknown metadata, hidden
            -- values, passwords, uploads and third-party plugins stay out.
            -- NATIVE_YES_NO is the control that App Builder calls Switch.
            and aapi.item_protection_level = 'Unrestricted'
            and aapi.encrypt_session_state = 'No'
            and aapi.display_as_code in (
              'NATIVE_TEXT_FIELD', 'NATIVE_TEXTAREA', 'NATIVE_NUMBER_FIELD',
              'NATIVE_SELECT_LIST', 'NATIVE_RADIOGROUP', 'NATIVE_CHECKBOX',
              'NATIVE_SINGLE_CHECKBOX', 'NATIVE_POPUP_LOV', 'NATIVE_SHUTTLE',
              'NATIVE_SELECT_ONE', 'NATIVE_SELECT_MANY', 'NATIVE_COMBOBOX',
              'NATIVE_YES_NO', 'NATIVE_DATE_PICKER_APEX', 'NATIVE_DATE_PICKER')
          ) ai
        where 1=1
          and not exists (
            select 1 from table(g_excluded_items) excluded
            where excluded.column_value = upper(ai.item_name))
          and (l_log_null_item_yn = 'Y' or ai.item_value is not null)
        order by
          ai.app_page_seq,
          ai.page_id,
          ai.item_name;

      $end -- $if $$apex $then

      null; -- Keep this in place incase APEX is not compiled
    $end -- $$no_op
  end snapshot_apex_items;

  procedure log_error(
    p_text in varchar2 default null,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
  is
    l_error_code number := nullif(sqlcode, 0);
    l_main_id logger_logs.id%type;
    l_proc_name varchar2(32767);
    l_lineno varchar2(100);
    l_text varchar2(32767);
    l_call_stack varchar2(4000);
    l_extra clob;
    l_depth_from_bottom pls_integer;

  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      if p_text is not null then
        l_text := p_text;
      elsif l_error_code is not null then
        l_text := sqlerrm;
      end if;

      if case when g_buffer_detail is null then ok_to_log(logger.g_error, p_scope)
           else capture_and_check(logger.g_error, l_text, p_scope, p_params, p_ref_id) end then
        l_depth_from_bottom := find_first_external_depth_from_bottom;
        get_debug_info(
          o_unit => l_proc_name,
          o_lineno => l_lineno,
          p_depth_from_bottom => l_depth_from_bottom);
        l_proc_name := normalize_unit_name(upper(l_proc_name));

        -- Truncate each component to fit within 4000 bytes on CALL_STACK.
        -- substrb respects multibyte character boundaries so no character is
        -- split regardless of whether the column uses BYTE or CHAR semantics.
        -- Outside an exception handler, format_error_stack/backtrace are
        -- empty; fall back to the live call stack so call_stack carries
        -- useful information instead of being effectively empty.
        declare
          l_error_stack varchar2(32767) := dbms_utility.format_error_stack;
          l_backtrace   varchar2(32767) := dbms_utility.format_error_backtrace;
          l_stack_bytes pls_integer;
        begin
          if l_error_stack is null then
            l_call_stack := format_current_call_stack(p_depth_from_bottom => l_depth_from_bottom);
          else
            l_call_stack  := substrb(l_error_stack, 1, 3999) || gc_line_feed;
            l_stack_bytes := lengthb(l_call_stack);
            if l_backtrace is not null and l_stack_bytes < 4000 then
              l_call_stack := l_call_stack || substrb(
                l_backtrace, 1, 4000 - l_stack_bytes);
              l_stack_bytes := lengthb(l_call_stack);
            end if;
            if l_stack_bytes < 4000 then
              l_call_stack := l_call_stack || substrb(
                format_current_call_stack(p_depth_from_bottom => l_depth_from_bottom), 1, 4000 - l_stack_bytes);
            end if;
          end if;
        end;

        l_extra := set_extra_with_params(p_extra => p_extra, p_params => p_params);

        persist_log(
          p_error_code => l_error_code,
          p_capture_error => true,
          p_unit_name => l_proc_name,
          p_scope => p_scope,
          p_logger_level => logger.g_error,
          p_extra => l_extra,
          p_text => l_text,
          p_call_stack => l_call_stack,
          p_line_no => l_lineno,
          p_ref_id => p_ref_id,
          po_id => l_main_id);

        -- Before the plugin, because a strict plugin can raise.
        if l_main_id is not null and g_history_started is not null then
          declare
            l_plugin_log rec_logger_log := g_plug_logger_log_error;
          begin
            -- writing_history looks for this procedure on the call stack.
            pragma inline(write_history, 'NO');
            write_history(l_main_id);
            -- A trigger on LOGGER_LOGS can log an error of its own.
            g_plug_logger_log_error := l_plugin_log;
          end;
        end if;

        -- Plugin
        $if $$logger_plugin_error $then

          if l_main_id is not null and not in_plugin then
            $if $$logger_debug $then
              dbms_output.put_line('Starting call to run_plugin error');
            $end

            -- in_plugin looks for this procedure on the call stack.
            pragma inline(run_plugin, 'NO');
            run_plugin(p_logger_log => g_plug_logger_log_error);
          end if; -- not in_plugin
        $end

      elsif g_history_size > 0 then
        keep_history(logger.g_error, l_text, p_scope, p_params, p_ref_id);
      end if; -- ok_to_log
    $end
  exception
    when others then
      if l_main_id is null then
        mark_failure('LOG_FAILED', sqlcode);
      else
        mark_failure('PLUGIN_FAILED', sqlcode, l_main_id);
        if g_plugin_strict then raise; end if;
      end if;
  end log_error;

  procedure log_permanent(
    p_text in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
  is
  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      if ok_to_log(logger.g_permanent, p_scope) then
        log_internal(
          p_text => p_text,
          p_log_level => logger.g_permanent,
          p_scope => p_scope,
          p_extra => p_extra,
          p_include_callstack => true,
          p_params => p_params,
          p_ref_id => p_ref_id);
      end if;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
  end log_permanent;

  procedure log_warning(
    p_text in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
  is
  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      if case when g_buffer_detail is null then ok_to_log(logger.g_warning, p_scope)
           else capture_and_check(logger.g_warning, p_text, p_scope, p_params, p_ref_id) end then
        log_internal(
          p_text => p_text,
          p_log_level => logger.g_warning,
          p_scope => p_scope,
          p_extra => p_extra,
          p_include_callstack => true,
          p_params => p_params,
          p_ref_id => p_ref_id);
      elsif g_history_size > 0 then
        keep_history(logger.g_warning, p_text, p_scope, p_params, p_ref_id);
      end if;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
  end log_warning;

  procedure log_warn(
    p_text in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
  is
  begin
    logger.log_warning(
      p_text => p_text,
      p_scope => p_scope,
      p_extra => p_extra,
      p_params => p_params,
      p_ref_id => p_ref_id);
  end log_warn;

  procedure log_information(
    p_text in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
  is
  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      if case when g_buffer_detail is null then ok_to_log(logger.g_information, p_scope)
           else capture_and_check(logger.g_information, p_text, p_scope, p_params, p_ref_id) end then
        log_internal(
          p_text => p_text,
          p_log_level => logger.g_information,
          p_scope => p_scope,
          p_extra => p_extra,
          p_include_callstack => true,
          p_params => p_params,
          p_ref_id => p_ref_id);
      elsif g_history_size > 0 then
        keep_history(logger.g_information, p_text, p_scope, p_params, p_ref_id);
      end if;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
  end log_information;

  procedure log_info(
    p_text in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
  is
  begin
    logger.log_information(
      p_text => p_text,
      p_scope => p_scope,
      p_extra => p_extra,
      p_params => p_params,
      p_ref_id => p_ref_id);
  end log_info;

  procedure log(
    p_text in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
  is
  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      if case when g_buffer_detail is null then ok_to_log(logger.g_debug, p_scope)
           else capture_and_check(logger.g_debug, p_text, p_scope, p_params, p_ref_id) end then
        log_internal(
          p_text => p_text,
          p_log_level => logger.g_debug,
          p_scope => p_scope,
          p_extra => p_extra,
          p_include_callstack => true,
          p_params => p_params,
          p_ref_id => p_ref_id);
      elsif g_history_size > 0 then
        keep_history(logger.g_debug, p_text, p_scope, p_params, p_ref_id);
      end if;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
  end log;

  function log_error(
    p_text   in varchar2 default null,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type
  is
  begin
    log_error(p_text, p_scope, p_extra, p_params, p_ref_id);
    return g_log_id;
  end log_error;

  function log_permanent(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type
  is
  begin
    log_permanent(p_text, p_scope, p_extra, p_params, p_ref_id);
    return g_log_id;
  end log_permanent;

  function log_warning(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type
  is
  begin
    log_warning(p_text, p_scope, p_extra, p_params, p_ref_id);
    return g_log_id;
  end log_warning;

  function log_warn(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type
  is
  begin
    log_warn(p_text, p_scope, p_extra, p_params, p_ref_id);
    return g_log_id;
  end log_warn;

  function log_information(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type
  is
  begin
    log_information(p_text, p_scope, p_extra, p_params, p_ref_id);
    return g_log_id;
  end log_information;

  function log_info(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type
  is
  begin
    log_info(p_text, p_scope, p_extra, p_params, p_ref_id);
    return g_log_id;
  end log_info;

  function log(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type
  is
  begin
    log(p_text, p_scope, p_extra, p_params, p_ref_id);
    return g_log_id;
  end log;

  function get_cgi_env(
    p_show_null   in boolean default false)
    return clob
  is
    l_cgienv clob;

    $if $$no_op is null or not $$no_op $then
      procedure append_cgi_env(
        p_name    in varchar2,
        p_val   in varchar2)
      is
        r_pad number := 30;
      begin
        if upper(replace(p_name, '-', '_')) in (
          'COOKIE', 'HTTP_COOKIE', 'HTTP_COOKIE2', 'HTTP_SET_COOKIE',
          'AUTHORIZATION', 'HTTP_AUTHORIZATION', 'PROXY_AUTHORIZATION',
          'HTTP_PROXY_AUTHORIZATION', 'REDIRECT_HTTP_AUTHORIZATION',
          'HTTP_X_API_KEY', 'HTTP_X_AUTH_TOKEN') then
          return;
        end if;
        if p_show_null or p_val is not null then
          l_cgienv := l_cgienv || rpad(p_name,r_pad,' ')||': '||p_val||gc_line_feed;
        end if;

      end append_cgi_env;
    $end

  begin
    $if $$no_op $then
      return null;
    $else
      for i in 1..nvl(owa.num_cgi_vars,0) loop
        append_cgi_env(
          p_name      => owa.cgi_var_name(i),
          p_val       => owa.cgi_var_val(i));

      end loop;

      return l_cgienv;
    $end
  end get_cgi_env;

  procedure log_userenv(
    p_detail_level in varchar2 default 'USER',-- ALL, NLS, USER, INSTANCE,
    p_show_null in boolean default false,
    p_scope in logger_logs.scope%type default null,
    p_level in logger_logs.logger_level%type default null)
  is
    l_extra clob;
  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      -- Gate: requires at least DEBUG level to be active (g_debug=16).
      -- The entry itself is stored as g_sys_context (64) to categorize its type,
      -- not as the activation threshold.
      if ok_to_log(nvl(p_level, logger.g_debug), p_scope) then
        l_extra := get_sys_context(
          p_detail_level => p_detail_level,
          p_vertical => true,
          p_show_null => p_show_null);

        log_internal(
          p_text => 'USERENV values stored in the EXTRA column',
          p_log_level => nvl(p_level, logger.g_sys_context),
          p_scope => p_scope,
          p_extra => l_extra);
      end if;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
  end log_userenv;

  procedure log_cgi_env(
    p_show_null in boolean default false,
    p_scope in logger_logs.scope%type default null,
    p_level in logger_logs.logger_level%type default null)
  is
    l_extra clob;
  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      -- Gate: requires at least DEBUG level to be active (g_debug=16).
      -- The entry itself is stored as g_sys_context (64) to categorize its type,
      -- not as the activation threshold.
      if ok_to_log(nvl(p_level, logger.g_debug), p_scope) then
        l_extra := get_cgi_env(p_show_null    => p_show_null);
        log_internal(
          p_text => 'CGI ENV values stored in the EXTRA column',
          p_log_level => nvl(p_level, logger.g_sys_context),
          p_scope => p_scope,
          p_extra => l_extra);
      end if;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
  end log_cgi_env;

  procedure log_character_codes(
    p_text in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_show_common_codes in boolean default true,
    p_level in logger_logs.logger_level%type default null)
  is
    l_dump clob;
  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      if ok_to_log(nvl(p_level, logger.g_debug), p_scope) then
        l_dump := get_character_codes(p_text,p_show_common_codes);

        log_internal(
          p_text => 'GET_CHARACTER_CODES output stored in the EXTRA column',
          p_log_level => nvl(p_level, logger.g_debug),
          p_scope => p_scope,
          p_extra => l_dump);
      end if;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
  end log_character_codes;

  procedure log_apex_items(
    p_text in varchar2 default 'Logged APEX Items: select * from logger_logs_apex_items where log_id = %s1',
    p_scope in logger_logs.scope%type default null,
    p_item_type in varchar2 default logger.g_apex_item_type_all,
    p_log_null_items in boolean default true,
    p_level in logger_logs.logger_level%type default null)
  is
    pragma autonomous_transaction;
    l_error varchar2(4000);
    l_updated_text varchar2(32767);
    l_updated_extra logger_logs.extra%type;
    l_main_id logger_logs.id%type;
    l_validating boolean := false;
  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      if ok_to_log(nvl(p_level, logger.g_debug), p_scope) then

        $if $$apex $then
          -- Validate p_item_type
          l_validating := true;
          assert(
            p_condition => upper(p_item_type) in (logger.g_apex_item_type_all, logger.g_apex_item_type_app, logger.g_apex_item_type_page) or logger.is_integer(p_item_type),
            p_message => logger.sprintf('APEX Item Scope was set to %s. Must be %s, %s, %s, or page number', p_item_type, logger.g_apex_item_type_all, logger.g_apex_item_type_app, logger.g_apex_item_type_page));

          l_validating := false;
          log_internal(
            p_text => p_text,
            p_log_level => nvl(p_level, logger.g_apex),
            p_scope => p_scope);

          l_main_id := g_log_id;
          if l_main_id is null then
            rollback;
            return;
          end if;
          -- Replace nothing else. Callers can pass texts with other percent signs.
          l_updated_text := replace(p_text, '%s1', l_main_id);
          if l_updated_text != p_text then
            -- Formatting can move the message across the TEXT limit in either
            -- direction. This procedure stores nothing else in EXTRA.
            if lengthb(l_updated_text) > 4000 then
              l_updated_extra := l_updated_text;
              l_updated_text := 'Text moved to EXTRA column';
            end if;
            update logger_logs ll
            set ll.text = l_updated_text,
                ll.extra = l_updated_extra
            where 1=1
              and ll.id = l_main_id;
          end if;

          snapshot_apex_items(
            p_log_id => l_main_id,
            p_item_type => upper(p_item_type),
            p_log_null_items => p_log_null_items);
        $else
          l_error := 'Error! Logger is not configured for APEX yet. ';

          log_internal(
            p_text => l_error,
            p_log_level => nvl(p_level, logger.g_apex),
            p_scope => p_scope);
        $end
      end if;
    $end
    commit;
    if l_main_id is not null then mark_stored(l_main_id); end if;
  exception
    when others then
      rollback;
      if l_validating then raise; end if;
      if l_main_id is null then
        mark_failure('LOG_FAILED', sqlcode);
      else
        mark_failure('SNAPSHOT_FAILED', sqlcode, l_main_id);
      end if;
  end log_apex_items;

  function format_timer(p_elapsed in interval day to second) return varchar2 is
    l_days number := abs(extract(day from p_elapsed));
    l_seconds varchar2(12);
  begin
    -- Trim only the fractional part. A whole second keeps both digits.
    l_seconds := to_char(abs(extract(second from p_elapsed)), 'FM00.000000');
    return case when p_elapsed < interval '0' second then '-' end
        || case when l_days > 0 then l_days || ' ' end
        || to_char(abs(extract(hour from p_elapsed)), 'FM00') || ':'
        || to_char(abs(extract(minute from p_elapsed)), 'FM00') || ':'
        || rtrim(rtrim(l_seconds, '0'), '.');
  end format_timer;

  $if $$no_op is null or not $$no_op $then
    -- As in 3.1.1, names compare by the current NLS settings.
    function find_timer(p_unit in logger_logs.unit_name%type) return pls_integer
    is
      l_empty tab_timer_index;
      l_index pls_integer;
      l_other pls_integer;
    begin
      begin
        if g_timer_index.exists(p_unit) then
          return g_timer_index(p_unit);
        end if;
        return null;
      exception
        when value_error then
          g_timer_index := l_empty;
      end;

      l_index := g_timers.first;
      while l_index is not null loop
        -- Names that are equal now are one timer. Keep the latest start.
        if g_timer_index.exists(g_timers(l_index).name) then
          l_other := g_timer_index(g_timers(l_index).name);
          if g_timers(l_other).started > g_timers(l_index).started then
            g_timers.delete(l_index);
          else
            g_timers.delete(l_other);
            g_timer_index(g_timers(l_index).name) := l_index;
          end if;
        else
          g_timer_index(g_timers(l_index).name) := l_index;
        end if;
        l_index := g_timers.next(l_index);
      end loop;
      return case when g_timer_index.exists(p_unit) then g_timer_index(p_unit) end;
    end find_timer;

    -- Call find_timer first. It repairs the index.
    procedure remove_timer(p_index in pls_integer)
    is
    begin
      g_timer_index.delete(g_timers(p_index).name);
      g_timers.delete(p_index);
    end remove_timer;

    -- Both ends use UTC. A session offset change must not add or subtract
    -- an hour from elapsed time.
    function finish_timer(p_index in pls_integer)
      return interval day to second
    is
      l_elapsed interval day to second;
    begin
      l_elapsed := sys_extract_utc(systimestamp) - g_timers(p_index).started;
      remove_timer(p_index);
      return l_elapsed;
    end finish_timer;
  $end

  -- 3.1.1 timers log at DEBUG and store TIMING. An explicit level controls both.
  procedure time_start(
    p_unit in logger_logs.unit_name%type,
    p_log_in_table in boolean default true,
    p_scope in logger_logs.scope%type default null,
    p_level in logger_logs.logger_level%type default null)
  is
    l_text varchar2(4000);
    l_pad varchar2(32767);
    $if $$no_op is null or not $$no_op $then
      l_timer rec_timer;
      l_index pls_integer;
    $end
  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      -- Restart an active name in place. COUNT is the number of active
      -- names even after a restart or a stop suppressed by the level gate.
      l_timer.name := p_unit;
      l_index := coalesce(find_timer(p_unit), g_timers.last + 1, 1);
      g_timer_index(p_unit) := l_index;
      l_timer.started := sys_extract_utc(systimestamp);
      g_timers(l_index) := l_timer;

      if ok_to_log(nvl(p_level, logger.g_debug), p_scope) then
        if g_timers.count > 1 then
          -- Use 'a' since lpad requires a value to pad
          l_pad := replace(lpad('a',least(g_timers.count, 100),'>')||' ', 'a', null);
        end if;

        l_text := l_pad||'START: '||p_unit;

        if p_log_in_table then
          persist_log(
            p_unit_name => p_unit,
            p_scope => p_scope,
            p_logger_level => nvl(p_level, logger.g_timing),
            p_text => l_text,
            po_id => g_log_id);
        end if;
      end if;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
  end time_start;

  procedure time_stop(
    p_unit in logger_logs.unit_name%type,
    p_scope in logger_logs.scope%type default null,
    p_level in logger_logs.logger_level%type default null)
  is
    $if $$no_op is null or not $$no_op $then
      l_index pls_integer;
    $end
    l_time_string varchar2(50);
    l_text varchar2(4000);
    l_pad varchar2(32767);
  begin
    begin_log;
    $if $$no_op $then
      null;
    $else
      l_index := find_timer(p_unit);
      if l_index is not null then
        if ok_to_log(nvl(p_level, logger.g_debug), p_scope) then
          if g_timers.count > 1 then
            -- Use 'a' since lpad requires a value to pad
            l_pad := replace(lpad('a',least(g_timers.count, 100),'>')||' ', 'a', null);
          end if;

          l_time_string := format_timer(finish_timer(l_index));

          l_text := l_pad||'STOP : '||p_unit ||' - '||l_time_string;

          persist_log(
            p_unit_name => p_unit,
            p_scope => p_scope,
            p_logger_level => nvl(p_level, logger.g_timing),
            p_text => l_text,
            po_id => g_log_id);
        else
          remove_timer(l_index);
        end if;
      end if;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
  end time_stop;

  function time_stop(
    p_unit in logger_logs.unit_name%type,
    p_scope in logger_logs.scope%type default null,
    p_log_in_table in boolean default true,
    p_level in logger_logs.logger_level%type default null)
    return varchar2
  is
    $if $$no_op is null or not $$no_op $then
      l_index pls_integer;
    $end
    l_time_string varchar2(50);
  begin
    begin_log;
    $if $$no_op $then
      return null;
    $else
      l_index := find_timer(p_unit);
      if l_index is not null then
        l_time_string := format_timer(finish_timer(l_index));

        if p_log_in_table and ok_to_log(nvl(p_level, logger.g_debug), p_scope) then
          persist_log(
            p_unit_name => p_unit,
            p_scope => p_scope,
            p_logger_level => nvl(p_level, logger.g_timing),
            p_text => l_time_string,
            po_id => g_log_id);
        end if;

        return l_time_string;
      end if;
      return null;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
      return null;
  end time_stop;

  function time_stop_seconds(
    p_unit in logger_logs.unit_name%type,
    p_scope in logger_logs.scope%type default null,
    p_log_in_table in boolean default true,
    p_level in logger_logs.logger_level%type default null)
    return number
  is
    $if $$no_op is null or not $$no_op $then
      l_index pls_integer;
    $end
    l_seconds number;
    l_interval interval day to second;
  begin
    begin_log;
    $if $$no_op $then
      return null;
    $else
      l_index := find_timer(p_unit);
      if l_index is not null then
        l_interval := finish_timer(l_index);
        l_seconds := extract(day from l_interval) * 86400 + extract(hour from l_interval) * 3600 + extract(minute from l_interval) * 60 + extract(second from l_interval);

        if p_log_in_table and ok_to_log(nvl(p_level, logger.g_debug), p_scope) then
          persist_log(
            p_unit_name => p_unit,
            p_scope => p_scope,
            p_logger_level => nvl(p_level, logger.g_timing),
            p_text => l_seconds,
            po_id => g_log_id);
        end if;

        return l_seconds;
      end if;
      return null;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
      return null;
  end time_stop_seconds;

  function time_stop_ds_interval(
    p_unit in logger_logs.unit_name%type,
    p_scope in logger_logs.scope%type default null,
    p_log_in_table in boolean default true,
    p_level in logger_logs.logger_level%type default null)
    return interval day to second
  is
    $if $$no_op is null or not $$no_op $then
      l_index pls_integer;
    $end
    l_interval interval day to second;
  begin
    begin_log;
    $if $$no_op $then
      return null;
    $else
      l_index := find_timer(p_unit);
      if l_index is not null then
        l_interval := finish_timer(l_index);

        if p_log_in_table and ok_to_log(nvl(p_level, logger.g_debug), p_scope) then
          persist_log(
            p_unit_name => p_unit,
            p_scope => p_scope,
            p_logger_level => nvl(p_level, logger.g_timing),
            p_text => l_interval,
            po_id => g_log_id);
        end if;

        return l_interval;
      end if;
      return null;
    $end
  exception
    when others then
      mark_failure('LOG_FAILED', sqlcode);
      return null;
  end time_stop_ds_interval;

  procedure time_reset
  is
  begin
    $if $$no_op $then
      null;
    $else
      g_timers.delete;
      g_timer_index.delete;
    $end
  end time_reset;

  -- Global values depend only on preference type and name.
  function global_pref_cached(
    p_name in logger_prefs.pref_name%type,
    p_type in logger_prefs.pref_type%type default g_pref_type_logger)
    return varchar2 result_cache
  is
    l_value logger_prefs.pref_value%type;
  begin
    select pref_value into l_value from logger_prefs
     where pref_name = p_name and pref_type = p_type
       -- NLS_COMP=LINGUISTIC could match several names. The first conditions use the index.
       and pref_name collate binary = p_name and pref_type collate binary = p_type;
    return l_value;
  exception when no_data_found then
    return null;
  end global_pref_cached;

  -- Key overrides by client ID and check the clock outside the result cache.
  function client_pref_cached(p_client_id in logger_prefs_by_client_id.client_id%type)
    return logger_prefs_by_client_id%rowtype result_cache
  is
    l_row logger_prefs_by_client_id%rowtype;
  begin
    -- NLS_COMP=LINGUISTIC could match several IDs. The first condition uses the index.
    select * into l_row from logger_prefs_by_client_id
     where client_id = p_client_id and client_id collate binary = p_client_id;
    return l_row;
  exception when no_data_found then
    return l_row;
  end client_pref_cached;

  function get_pref(
    p_pref_name in logger_prefs.pref_name%type,
    p_pref_type in logger_prefs.pref_type%type default logger.g_pref_type_logger)
    return varchar2
  is
    l_name logger_prefs.pref_name%type := upper(p_pref_name);
    l_type logger_prefs.pref_type%type := upper(p_pref_type);
    l_client_id logger_prefs_by_client_id.client_id%type;
    l_client logger_prefs_by_client_id%rowtype;
    $if $$logger_debug $then
      l_scope varchar2(30) := 'get_pref';
    $end
  begin
    $if $$no_op $then
      return null;
    $else
      $if $$logger_debug $then
        dbms_output.put_line(l_scope || ' select pref');
      $end
      if l_type = g_pref_type_logger and l_name in (gc_pref_level, gc_pref_include_call_stack) then
        l_client_id := sys_context('userenv', 'client_identifier');
        if l_client_id is not null then
          l_client := client_pref_cached(l_client_id);
          if l_client.expiry_date > sysdate then
            if l_name = gc_pref_level then return l_client.logger_level; end if;
            return l_client.include_call_stack;
          end if;
        end if;
      end if;
      return global_pref_cached(l_name, l_type);
    $end
  end get_pref;

  function can_update_logger_prefs return boolean
    accessible by (trigger biu_logger_prefs) is
  begin
    return g_can_update_logger_prefs;
  end can_update_logger_prefs;

  $if $$no_op $then
  $else
  -- Every log call reads the LEVEL row, so that row carries a copy of the size.
  -- Commit both at once. An open change of that row would block SET_LEVEL.
  procedure store_error_history(p_size in varchar2) is
    pragma autonomous_transaction;
  begin
    update logger_prefs set pref_value = p_size
     where pref_type = g_pref_type_logger and pref_name = gc_pref_error_history
       and pref_type collate binary = g_pref_type_logger and pref_name collate binary = gc_pref_error_history;
    if sql%rowcount = 0 then
      insert into logger_prefs(pref_type, pref_name, pref_value)
      values (g_pref_type_logger, gc_pref_error_history, p_size);
    end if;
    update logger_prefs set history_size = to_number(p_size)
     where pref_type = g_pref_type_logger and pref_name = gc_pref_level
       and pref_type collate binary = g_pref_type_logger and pref_name collate binary = gc_pref_level;
    commit;
  exception
    when others then
      rollback;
      raise;
  end store_error_history;
  $end

  procedure set_pref(
    p_pref_type in logger_prefs.pref_type%type,
    p_pref_name in logger_prefs.pref_name%type,
    p_pref_value in logger_prefs.pref_value%type)
  as
    l_pref_type  logger_prefs.pref_type%type  := trim(upper(p_pref_type));
    l_pref_name  logger_prefs.pref_name%type  := trim(upper(p_pref_name));
    l_pref_value logger_prefs.pref_value%type := p_pref_value;
    l_known_name logger_prefs.pref_name%type;
    l_err_msg    varchar2(4000);
  begin

    $if $$no_op $then
      null;
    $else
      g_can_update_logger_prefs := true;

      if l_pref_type = logger.g_pref_type_logger then
        -- Validate changes to built-in Logger preferences.
        if admin_security_check then null; end if;

        -- Other sessions compare in binary form, so store exact names and values.
        l_pref_type := logger.g_pref_type_logger;
        l_known_name := coalesce(
          numeric_logger_pref_name(l_pref_name),
          exact_spelling(l_pref_name, sys.odcivarchar2list(
            gc_pref_level,
            gc_pref_error_history,
            gc_pref_include_call_stack,
            gc_pref_protect_admin_procs,
            gc_pref_install_schema,
            gc_pref_purge_min_level,
            gc_pref_logger_version,
            gc_pref_logger_debug,
            gc_pref_plugin_fn_error)));
        l_pref_name := coalesce(l_known_name, l_pref_name);

        -- Delegating administration must not delegate callback selection.
        if l_pref_name = gc_pref_plugin_fn_error
          and sys_context('USERENV','SESSION_USER') <> sys_context('USERENV','CURRENT_USER') then
          raise_application_error(-20000, 'Only the Logger install schema owner may change PLUGIN_FN_ERROR.');
        end if;

        -- Normalize numeric prefs with strict decimal validation so malformed
        -- values cannot be silently truncated to an integer prefix.
        if is_numeric_logger_pref_name(l_pref_name) then
          l_pref_value := normalize_integer_pref(p_pref_value);
        elsif l_pref_name = gc_pref_error_history then
          l_pref_value := case when regexp_like(trim(p_pref_value), '^[0-9]{1,4}$')
            then to_char(to_number(trim(p_pref_value))) end;
        elsif l_pref_name in (gc_pref_level, gc_pref_purge_min_level) then
          l_pref_value := convert_level_num_to_char(convert_level_char_to_num(upper(trim(p_pref_value))));
        elsif l_pref_name in (gc_pref_logger_debug, gc_pref_include_call_stack, gc_pref_protect_admin_procs) then
          l_pref_value := exact_spelling(p_pref_value, sys.odcivarchar2list('TRUE', 'FALSE'));
        elsif l_pref_name = gc_pref_plugin_fn_error then
          l_pref_value := coalesce(exact_spelling(p_pref_value, sys.odcivarchar2list('NONE')), p_pref_value);
        end if;

        if p_pref_value is null then
          l_err_msg := 'must have a value';
        elsif l_known_name is null then
          l_err_msg := 'unknown LOGGER preference';
        elsif l_pref_name in (gc_pref_logger_debug, gc_pref_include_call_stack, gc_pref_protect_admin_procs)
          and l_pref_value is null then
          l_err_msg := 'must be TRUE or FALSE';
        elsif l_pref_name = gc_pref_error_history
          and (l_pref_value is null or to_number(l_pref_value) > gc_max_history) then
          l_err_msg := 'must be an integer from 0 (off) to ' || gc_max_history;
        elsif is_numeric_logger_pref_name(l_pref_name) and (l_pref_value is null or not is_integer(l_pref_value)) then
          l_err_msg := 'must be a number or decimal value';
        elsif is_numeric_logger_pref_name(l_pref_name) and is_integer(l_pref_value) and to_number(l_pref_value) <= 0 then
          l_err_msg := 'must be a positive integer';
        elsif l_pref_name in (gc_pref_purge_min_level, gc_pref_level) and not is_valid_level(l_pref_value) then
          l_err_msg := 'must be one of the following values: ' || get_all_level_names;
        elsif l_pref_name in (gc_pref_install_schema, gc_pref_logger_version) then
          l_err_msg := 'can not change this value';
        elsif l_pref_name = gc_pref_plugin_fn_error
          and not is_valid_plugin_fn_name(l_pref_value) then
          l_err_msg := 'invalid plugin procedure name. Use procedure, package.procedure, schema.package.procedure or NONE';
        end if;

        assert(l_err_msg is null, logger.sprintf('Preference LOGGER.%s1: %s2', p_pref_name, l_err_msg));

        -- Route special preferences to their dedicated procedures
        if l_pref_name = gc_pref_level then
          logger.set_level(p_level => l_pref_value);
          goto end_method;
        elsif l_pref_name = gc_pref_error_history then
          store_error_history(l_pref_value);
          goto end_method;
        end if;

      end if; -- l_pref_type = logger.g_pref_type_logger

      merge into logger_prefs p
      using (select l_pref_type pref_type, l_pref_name pref_name, l_pref_value pref_value
             from dual) args
      on ( 1=1
        and p.pref_type = args.pref_type
        and p.pref_name = args.pref_name
        and p.pref_type collate binary = args.pref_type
        and p.pref_name collate binary = args.pref_name)
      when matched then
        update
        set p.pref_value =  args.pref_value
      when not matched then
        insert (pref_type, pref_name ,pref_value)
      values
        (args.pref_type, args.pref_name ,args.pref_value);

      <<end_method>>
      g_can_update_logger_prefs := false;
    $end -- $no_op

  exception
    when others then
      g_can_update_logger_prefs := false;
      raise;
  end set_pref;

  procedure del_pref(
    p_pref_type in logger_prefs.pref_type%type,
    p_pref_name in logger_prefs.pref_name%type)
  is
    l_pref_type logger_prefs.pref_type%type := trim(upper(p_pref_type));
    l_pref_name logger_prefs.pref_name%type := trim(upper (p_pref_name));
  begin
    $if $$no_op $then
      null;
    $else
      if l_pref_type = logger.g_pref_type_logger then
        raise_application_error(-20001, 'Can not delete ' || l_pref_type || '. Reserved for Logger');
      end if;

      -- biu_logger_prefs fires on INSERT/UPDATE only, not DELETE — no bypass needed here
      delete from logger_prefs
      where 1=1
        and pref_type = l_pref_type
        and pref_name = l_pref_name
        and pref_type collate binary = l_pref_type
        and pref_name collate binary = l_pref_name;
    $end
  end del_pref;

  procedure purge_impl(
    p_purge_after_days in number,
    p_purge_min_level in number,
    p_use_pref_level in boolean)
  is
    pragma autonomous_transaction;
    $if $$no_op is null or not $$no_op $then
      type t_policy is table of logger_prefs.pref_value%type index by varchar2(255);
      l_policy t_policy;
      l_min_level number := p_purge_min_level;
      l_default_days number;
      l_today date;
      type t_cutoffs is table of logger_logs.time_stamp%type index by pls_integer;
      l_cutoffs t_cutoffs;
      l_level pls_integer;

      function pref_days(p_name in varchar2) return number is
        l_value logger_prefs.pref_value%type;
      begin
        if not l_policy.exists(p_name) then
          return null;
        end if;
        l_value := l_policy(p_name);
        assert(is_integer(l_value) and to_number(l_value) > 0,
          p_name || ' must be a positive integer');
        return to_number(l_value);
      end pref_days;

      procedure plan_level(p_level in pls_integer, p_pref_name in varchar2) is
        l_days number;
      begin
        if p_level >= l_min_level then
          l_days := coalesce(pref_days(p_pref_name), l_default_days);
          l_cutoffs(p_level) := cast(l_today - l_days as timestamp);
        end if;
      end plan_level;
    $end
  begin
    $if $$no_op $then
      null;
    $else
      if admin_security_check then
        -- Read all defaults at one statement SCN, outside the caller's transaction.
        for pref in (
          select pref_name, pref_value from logger_prefs
           where pref_type = g_pref_type_logger and pref_name like 'PURGE%'
             and pref_type collate binary = g_pref_type_logger
        ) loop
          l_policy(pref.pref_name) := pref.pref_value;
        end loop;
        if p_use_pref_level and l_policy.exists(gc_pref_purge_min_level) then
          l_min_level := convert_level_char_to_num(upper(trim(l_policy(gc_pref_purge_min_level))));
        end if;
        assert(convert_level_num_to_char(l_min_level) is not null,
          'Invalid PURGE_MIN_LEVEL. Expected one of: ' || get_all_level_names);
        l_default_days := coalesce(p_purge_after_days, pref_days(gc_pref_purge_after_days));
        assert(l_default_days > 0 and l_default_days = trunc(l_default_days),
          'PURGE_AFTER_DAYS must be a positive integer');

        -- Validate every eligible cutoff before the first per-level commit.
        -- PERMANENT is deliberately absent even for an OFF threshold.
        l_today := trunc(cast(sys_extract_utc(systimestamp) as date));
        plan_level(g_error,       gc_pref_purge_after_days_error);
        plan_level(g_warning,     gc_pref_purge_after_days_warn);
        plan_level(g_information, gc_pref_purge_after_days_info);
        plan_level(g_debug,       gc_pref_purge_after_days_debug);
        plan_level(g_timing,      gc_pref_purge_after_days_time);
        plan_level(g_sys_context, gc_pref_purge_after_days_sys);
        plan_level(g_apex,        gc_pref_purge_after_days_apex);

        l_level := l_cutoffs.first;
        while l_level is not null loop
          delete from logger_logs
           where logger_level = l_level
             and time_stamp < l_cutoffs(l_level);
          commit;
          l_level := l_cutoffs.next(l_level);
        end loop;
      end if;
    $end
    commit;
  end purge_impl;

  procedure purge(
    p_purge_after_days in number default null,
    p_purge_min_level  in number)
  is
  begin
    $if $$no_op $then
      null;
    $else
      purge_impl(p_purge_after_days, p_purge_min_level, p_use_pref_level => false);
    $end
  end purge;

  procedure purge(
    p_purge_after_days in varchar2 default null,
    p_purge_min_level in varchar2 default null)
  is
  begin
    $if $$no_op $then
      null;
    $else
      assert(p_purge_after_days is null or is_integer(p_purge_after_days),
        'PURGE_AFTER_DAYS must be a positive integer');
      purge_impl(
        p_purge_after_days => to_number(p_purge_after_days),
        p_purge_min_level => convert_level_char_to_num(upper(trim(p_purge_min_level))),
        p_use_pref_level => p_purge_min_level is null);
    $end
  end purge;

  procedure purge_all
  is
    l_purge_level number  := g_permanent;
    pragma autonomous_transaction;
  begin
    $if $$no_op $then
      null;
    $else
      if admin_security_check then
        delete from logger_logs where logger_level > l_purge_level;
      end if;
    $end
    commit;
  end purge_all;

  procedure status(
    p_output_format in varchar2 default null) -- SQL-DEVELOPER | HTTP | HTML | DBMS_OUTPUT
  is
    l_debug varchar2(50) := 'Disabled';
    l_expiry logger_prefs.pref_value%type;
    l_apex varchar2(50) := 'Disabled';
    dummy varchar2(255);
    l_output_format varchar2(30);
    l_version varchar2(20);
    l_client_identifier logger_prefs_by_client_id.client_id%type;

    -- For current client info
    l_cur_logger_level logger_prefs_by_client_id.logger_level%type;
    l_cur_include_call_stack logger_prefs_by_client_id.include_call_stack%type;
    l_cur_expiry_date logger_prefs_by_client_id.expiry_date%type;

    -- Escape text nodes only. Build entity prefixes without triggering
    -- substitution variables in SQL*Plus and SQLcl installation scripts.
    function html_text(p_text in varchar2) return varchar2 is
      c_amp constant varchar2(1) := chr(38);
      l_text varchar2(32767);
    begin
      l_text := replace(p_text, c_amp, c_amp || 'amp;');
      l_text := replace(l_text, '<', c_amp || 'lt;');
      l_text := replace(l_text, '>', c_amp || 'gt;');
      l_text := replace(l_text, '"', c_amp || 'quot;');
      return replace(l_text, chr(39), c_amp || '#39;');
    end html_text;

    procedure display_output(
      p_name  in varchar2,
      p_value in varchar2)
    is
    begin
      if l_output_format = 'SQL-DEVELOPER' then
        dbms_output.put_line('<pre>'||html_text(rpad(p_name,25))||': <strong>'||html_text(p_value)||'</strong></pre>');
      elsif l_output_format in ('HTTP', 'HTML') then
        htp.p('<br />'||html_text(p_name)||': <strong>'||html_text(p_value)||'</strong>');
      else
        dbms_output.put_line(rpad(p_name,25)||': '||p_value);
      end if;

    end display_output;

    procedure display_job(p_label varchar2, p_job_name varchar2, p_call varchar2) is
      l_enabled user_scheduler_jobs.enabled%type;
      l_action user_scheduler_jobs.job_action%type;
      l_type user_scheduler_jobs.job_type%type;
      l_program user_scheduler_jobs.program_name%type;
    begin
      select enabled, job_action, job_type, program_name into l_enabled, l_action, l_type, l_program
      from user_scheduler_jobs where job_name = p_job_name;
      if l_program is not null or nvl(l_type,'?') <> 'PLSQL_BLOCK' or l_action is null
         -- Same rule as the uninstall check in check_schema.sql: own prefix, arguments and commit are fine.
         or not regexp_like(regexp_replace(upper(l_action),'[[:space:]"]',''),
              '^BEGIN(' || replace(upper(sys_context('userenv','current_user')),'$','\$') || '\.)?' || replace(upper(p_call),'.','\.') ||
              '(\([^;]*\))?;(COMMIT;)?END;$') then
        display_output(p_label, 'CONFLICT - check ' || p_job_name);
      elsif l_enabled = 'TRUE' then
        display_output(p_label, 'ENABLED');
      else
        display_output(p_label, 'DISABLED - schedule ' || p_call || ' externally');
      end if;
    exception
      when no_data_found then
        display_output(p_label, 'NOT INSTALLED - schedule ' || p_call || ' externally');
    end display_job;

  begin
    if p_output_format is null then
      begin
        dummy := owa_util.get_cgi_env('HTTP_HOST');
        l_output_format := 'HTTP';
      exception
        when value_error then
        l_output_format := 'DBMS_OUTPUT';
        dbms_output.enable;
      end;
    else
      l_output_format := upper(trim(p_output_format));
    end if;

    $if $$no_op $then
      display_output('Debug Level','NO-OP, Logger completely disabled.');
    $else
      $if $$apex $then
        l_apex := 'Enabled';
      $end

      l_debug := nvl(global_pref_cached(gc_pref_level), 'MISSING: LOGGER.LEVEL');
      l_version := get_pref(logger.gc_pref_logger_version);

      display_output('Logger Version',l_version);
      display_output('Debug Level',l_debug);
      display_output('Capture Call Stack',global_pref_cached(logger.gc_pref_include_call_stack));
      display_output('Protect Admin Procedures',committed_protection);
      display_output('Error history',
        case when nvl(get_pref(gc_pref_error_history), '0') = '0' then 'OFF'
             else get_pref(gc_pref_error_history) || ' calls' end);
      display_output('APEX Tracing',l_apex);
      display_job('Log purge job', 'LOGGER_PURGE_JOB', 'logger.purge');
      display_job('Client expiry job', 'LOGGER_UNSET_PREFS_BY_CLIENT', 'logger.unset_client_level');
      display_output('Min. Purge Level',get_pref(logger.gc_pref_purge_min_level));
      display_output('Purge Older Than',get_pref(logger.gc_pref_purge_after_days)||' days');
      l_expiry := get_pref(gc_pref_client_id_expire_hours);
      display_output('Pref by client_id expire hours',
        case when l_expiry is null then 'MISSING: LOGGER.PREF_BY_CLIENT_ID_EXPIRE_HOURS' else l_expiry || ' hours' end);

      -- Show the plugin only when compiled in.
      $if $$logger_plugin_error $then
        display_output('PLUGIN_FN_ERROR',get_pref(logger.gc_pref_plugin_fn_error));
      $end

      -- Warn if this build includes internal debugging.
      $if $$logger_debug $then
        display_output('LOGGER_DEBUG',get_pref(logger.gc_pref_logger_debug) || '   *** SHOULD BE TURNED OFF!!! SET TO FALSE ***');
      $end

      l_client_identifier := sys_context('userenv','client_identifier');
      if l_client_identifier is not null then
        -- Since the client_identifier exists, try to see if there exists a record session sepecfic logging level
        -- Note: this query should only return 0..1 rows
        begin
          select logger_level, include_call_stack, expiry_date
          into l_cur_logger_level, l_cur_include_call_stack, l_cur_expiry_date
          from logger_prefs_by_client_id
          where client_id = l_client_identifier and client_id collate binary = l_client_identifier
            and expiry_date > sysdate;

          display_output('Client Identifier', l_client_identifier);
          display_output('Client - Debug Level', l_cur_logger_level);
          display_output('Client - Call Stack', l_cur_include_call_stack);
          display_output('Client - Expiry Date', logger.tochar(l_cur_expiry_date));
        exception
          when no_data_found then
            null; -- No client specific logging set
        end;
      end if; -- client_identifier exists

      display_output('For all client info see', 'logger_prefs_by_client_id');

      for r in (
        select scope, logger_level, expires_utc from logger_scope_levels
         where expires_utc is null or expires_utc > cast(sys_extract_utc(systimestamp) as date)
         order by scope
      ) loop
        display_output('Scope level', r.scope || ' = ' || r.logger_level || ', expires: '
          || case when r.expires_utc is null then 'never'
               else to_char(r.expires_utc, 'yyyy-mm-dd hh24:mi:ss', 'nls_calendar=gregorian') || ' UTC' end);
      end loop;

    $end
  end status;

  function get_caller_info return varchar2 is
  begin
    return 'Host: '||sys_context('USERENV','HOST')
      || ', IP: '||sys_context('USERENV','IP_ADDRESS')
      || ', TERMINAL: '||sys_context('USERENV','TERMINAL')
      || ', OS_USER: '||sys_context('USERENV','OS_USER')
      || ', CURRENT_USER: '||sys_context('USERENV','CURRENT_USER')
      || ', SESSION_USER: '||sys_context('USERENV','SESSION_USER');
  end get_caller_info;

  procedure set_level(
    p_level in varchar2 default logger.g_debug_name,
    p_client_id in logger_prefs_by_client_id.client_id%type default null,
    p_include_call_stack in varchar2 default null,
    p_client_id_expire_hours in number default null
  )
  is
    l_level varchar2(20);
    l_ctx varchar2(2000);
    l_include_call_stack varchar2(255);
    l_client_id_expire_hours number;
    l_history_size number;
    l_expiry_pref logger_prefs.pref_value%type;
    l_created_date logger_prefs_by_client_id.created_date%type;
    l_expiry_date logger_prefs_by_client_id.expiry_date%type;

    l_id logger_logs.id%type;
    pragma autonomous_transaction;
  begin
    $if $$no_op $then
      raise_application_error (-20000,
          'Either the NO-OP version of Logger is installed or it is compiled for NO-OP,  so you cannot set the level.');
    $else
      l_level := upper(trim(p_level));

      if is_integer(p_str => l_level) then
        l_level := convert_level_num_to_char(p_level => l_level);
      end if;

      l_include_call_stack := coalesce(trim(upper(p_include_call_stack)), global_pref_cached(gc_pref_include_call_stack));

      assert(
        is_valid_level(l_level),
        '"LEVEL" must be one of the following values: ' ||
          g_off_name || ', ' || g_permanent_name || ', ' || g_error_name || ', ' || g_warning_name || ', ' ||
          g_information_name || ', ' || g_debug_name || ', ' || g_timing_name || '. ' ||
          g_sys_context_name || ' and ' || g_apex_name || ' are deprecated as filter levels and will be mapped to DEBUG.');
      -- A linguistic comparison also accepts similar names. Store the exact one.
      l_level := convert_level_num_to_char(convert_level_char_to_num(l_level));
      assert(l_include_call_stack in ('TRUE', 'FALSE'), 'l_include_call_stack must be TRUE or FALSE');

      -- As in 3.1.1, any caller may set a temporary client level (ADR-0021).
      if p_client_id is not null or admin_security_check then
        l_ctx := get_caller_info;

        -- SYS_CONTEXT and APEX label entries and cannot act as filter thresholds.
        -- set_level('SYS_CONTEXT'/'APEX') is meaningless so remap to DEBUG.
        -- TIMING remains a valid threshold for explicit p_level => g_timing.
        if l_level in (logger.g_apex_name, logger.g_sys_context_name) then
          logger.ins_logger_logs(
            p_logger_level => logger.g_warning,
            p_text =>
              logger.sprintf('Logger level: %s1 is deprecated as a filter level. Set for client_id %s2. Automatically setting to %s3', l_level, nvl(p_client_id, '<global>'), logger.g_debug_name),
            po_id => l_id);

          l_level := logger.g_debug_name;
        end if;

        -- Separate updates/inserts for client_id or global settings
        if p_client_id is not null then
          if p_client_id_expire_hours is null then
            l_expiry_pref := global_pref_cached(gc_pref_client_id_expire_hours);
            assert(is_integer(l_expiry_pref) and to_number(l_expiry_pref) > 0,
              'LOGGER.PREF_BY_CLIENT_ID_EXPIRE_HOURS must be a positive integer');
            l_client_id_expire_hours := to_number(l_expiry_pref);
          else
            -- Explicit durations may be fractional. Zero expires immediately.
            assert(p_client_id_expire_hours >= 0, 'p_client_id_expire_hours cannot be negative');
            l_client_id_expire_hours := p_client_id_expire_hours;
          end if;
          -- Zero lifetime must satisfy expiry_date >= created_date even
          -- if the MERGE starts in the next second.
          l_created_date := sysdate;
          l_expiry_date := l_created_date + l_client_id_expire_hours/24;

          merge into logger_prefs_by_client_id ci
          using (select p_client_id client_id from dual) s
            on (ci.client_id = s.client_id and ci.client_id collate binary = s.client_id)
          when matched then update
            set logger_level = l_level,
              include_call_stack = l_include_call_stack,
              expiry_date = l_expiry_date,
              created_date = l_created_date
          when not matched then
            insert(ci.client_id, ci.logger_level, ci.include_call_stack, ci.created_date, ci.expiry_date)
            values(p_client_id, l_level, l_include_call_stack, l_created_date, l_expiry_date)
          ;

        else
          -- Global settings
          g_can_update_logger_prefs := true;
          -- An explicit global change also repairs a deleted LEVEL row.
          l_history_size := to_number(nvl(global_pref_cached(gc_pref_error_history), '0'));
          merge into logger_prefs p
          using (select g_pref_type_logger pref_type, gc_pref_level pref_name from dual) s
             on (p.pref_type = s.pref_type and p.pref_name = s.pref_name
               and p.pref_type collate binary = s.pref_type and p.pref_name collate binary = s.pref_name)
          when matched then update set pref_value = l_level
          when not matched then insert (pref_type, pref_name, pref_value, history_size)
            values (s.pref_type, s.pref_name, l_level, l_history_size);
          g_can_update_logger_prefs := false;
        end if;

        logger.ins_logger_logs(
          p_logger_level => logger.g_information,
          p_text => 'Log level set to ' || l_level || ' for client_id: ' || nvl(p_client_id, '<global>') ||
            -- The stack argument applies to client overrides only.
            case when p_client_id is not null then ', include_call_stack=' || l_include_call_stack end ||
            ' by ' || l_ctx,
          po_id => l_id);

      end if; -- admin_security_check
    $end
    commit;
  exception
    when others then
      g_can_update_logger_prefs := false;
      raise;
  end set_level;

  procedure set_scope_level(
    p_scope in varchar2,
    p_level in varchar2,
    p_expire_hours in number)
  is
    pragma autonomous_transaction;
    l_scope varchar2(32767) := lower(p_scope);
    l_level varchar2(32767) := upper(trim(p_level));
    l_now date := cast(sys_extract_utc(systimestamp) as date);
    l_expires date;
    l_count pls_integer;
    l_id logger_logs.id%type;
  begin
    $if $$no_op $then
      raise_application_error(-20000, 'The NO-OP version of Logger cannot set a scope level.');
    $else
      if admin_security_check then
        assert(lengthb(l_scope) <= 1000, 'p_scope is required and limited to 1000 bytes');
        assert(substr(l_scope, -1) not in ('.', '%'),
          'Name the scope without a wildcard. The rule includes everything below it.');
        if is_integer(l_level) then
          l_level := convert_level_num_to_char(to_number(l_level));
        end if;
        assert(is_valid_level(l_level)
            and convert_level_char_to_num(l_level) not in (g_sys_context, g_apex),
          'p_level must be OFF, PERMANENT, ERROR, WARNING, INFORMATION, DEBUG or TIMING');
        -- A linguistic comparison also accepts similar names. Store the exact one.
        l_level := convert_level_num_to_char(convert_level_char_to_num(l_level));
        assert(p_expire_hours is null or p_expire_hours > 0,
          'p_expire_hours must be positive. Use NULL for a rule without expiry.');
        l_expires := l_now + p_expire_hours / 24;

        -- Serialize administrators for the limit. Log calls only read.
        lock table logger_scope_levels in exclusive mode;
        delete from logger_scope_levels
         where expires_utc <= l_now
            or (scope = l_scope and scope collate binary = l_scope);
        select count(*) into l_count from logger_scope_levels;
        assert(l_count < gc_max_scope_rules,
          'No more than ' || gc_max_scope_rules || ' scope levels can be active. Remove one first.');
        insert into logger_scope_levels(scope, logger_level, expires_utc)
        values (l_scope, l_level, l_expires);

        logger.ins_logger_logs(
          p_logger_level => logger.g_information,
          p_text => 'Log level set to ' || l_level || ' for scope: ' || l_scope || ', expires: '
            || case when l_expires is null then 'never'
                 else to_char(l_expires, 'yyyy-mm-dd hh24:mi:ss', 'nls_calendar=gregorian') || ' UTC' end
            || ' by ' || get_caller_info,
          po_id => l_id);
      end if;
    $end
    commit;
  exception
    when others then
      rollback;
      raise;
  end set_scope_level;

  procedure unset_scope_level(p_scope in varchar2)
  is
    pragma autonomous_transaction;
    l_id logger_logs.id%type;
  begin
    $if $$no_op $then
      null;
    $else
      if admin_security_check then
        assert(p_scope is not null, 'p_scope is a required value');
        delete from logger_scope_levels
         where scope = lower(p_scope) and scope collate binary = lower(p_scope);
        if sql%rowcount > 0 then
          logger.ins_logger_logs(
            p_logger_level => logger.g_information,
            p_text => 'Log level removed for scope: ' || lower(p_scope) || ' by ' || get_caller_info,
            po_id => l_id);
        end if;
      end if;
    $end
    commit;
  exception
    when others then
      rollback;
      raise;
  end unset_scope_level;

  procedure unset_client_level(p_client_id in logger_prefs_by_client_id.client_id%type)
  as
    pragma autonomous_transaction;
  begin
    $if $$no_op $then
      null;
    $else
      assert(p_client_id is not null, 'p_client_id is a required value');

      delete from logger_prefs_by_client_id
       where client_id = p_client_id and client_id collate binary = p_client_id;
    $end
    commit;
  end unset_client_level;

  procedure unset_client_level
  as
    pragma autonomous_transaction;
  begin
    $if $$no_op $then
      null;
    $else
      delete from logger_prefs_by_client_id where expiry_date <= sysdate;
    $end
    commit;
  end unset_client_level;

  procedure unset_client_level_all
  as
    pragma autonomous_transaction;
  begin
    $if $$no_op $then
      null;
    $else
      delete from logger_prefs_by_client_id;
    $end
    commit;
  end unset_client_level_all;

  procedure sqlplus_format
  is
  begin
    begin
      execute immediate 'begin dbms_output.enable(1000000); end;';
    exception when others then null;
    end;
    dbms_output.put_line('set linesize 200');
    dbms_output.put_line('set pagesize 100');

    dbms_output.put_line('column id format 999999');
    dbms_output.put_line('column text format a75');
    dbms_output.put_line('column call_stack format a100');
    dbms_output.put_line('column extra format a100');

  end sqlplus_format;

  function tochar(
    p_val in number)
    return varchar2
  as
  begin
    return to_char(p_val);
  end tochar;

  function tochar(
    p_val in date)
    return varchar2
  as
  begin
    return to_char(p_val, gc_date_format);
  end tochar;

  function tochar(
    p_val in timestamp)
    return varchar2
  as
  begin
    return to_char(p_val, gc_timestamp_format);
  end tochar;

  function tochar(
    p_val in timestamp with time zone)
    return varchar2
  as
  begin
    return to_char(p_val, gc_timestamp_tz_format);
  end tochar;

  function tochar(
    p_val in timestamp with local time zone)
    return varchar2
  as
  begin
    return to_char(p_val, gc_timestamp_tz_format);
  end tochar;

  -- Preserve NULL when converting a BOOLEAN.
  function tochar(
    p_val in boolean)
    return varchar2
  as
  begin
    return case p_val when true then 'TRUE' when false then 'FALSE' else null end;
  end tochar;

  -- Handle Parameters
  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in varchar2
  )
  as
    l_param logger.rec_param;
  begin
    $if $$no_op $then
      null;
    $else
      l_param.name := p_name;
      l_param.val := p_val;
      -- COUNT + 1 can already exist after a caller deletes an entry.
      p_params(nvl(p_params.last, 0) + 1) := l_param;
    $end
  end append_param;

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in number)
  as
    l_param logger.rec_param;
  begin
    $if $$no_op $then
      null;
    $else
      logger.append_param(p_params => p_params, p_name => p_name, p_val => logger.tochar(p_val => p_val));
    $end
  end append_param;

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in date)
  as
    l_param logger.rec_param;
  begin
    $if $$no_op $then
      null;
    $else
      logger.append_param(p_params => p_params, p_name => p_name, p_val => logger.tochar(p_val => p_val));
    $end
  end append_param;

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in timestamp)
  as
    l_param logger.rec_param;
  begin
    $if $$no_op $then
      null;
    $else
      logger.append_param(p_params => p_params, p_name => p_name, p_val => logger.tochar(p_val => p_val));
    $end
  end append_param;

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in timestamp with time zone)
  as
    l_param logger.rec_param;
  begin
    $if $$no_op $then
      null;
    $else
      logger.append_param(p_params => p_params, p_name => p_name, p_val => logger.tochar(p_val => p_val));
    $end
  end append_param;

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in timestamp with local time zone)
  as
    l_param logger.rec_param;
  begin
    $if $$no_op $then
      null;
    $else
      logger.append_param(p_params => p_params, p_name => p_name, p_val => logger.tochar(p_val => p_val));
    $end
  end append_param;

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in boolean)
  as
    l_param logger.rec_param;
  begin
    $if $$no_op $then
      null;
    $else
      logger.append_param(p_params => p_params, p_name => p_name, p_val => logger.tochar(p_val => p_val));
    $end
  end append_param;

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name   in varchar2,
    p_val    in clob,
    p_length in number default 4000)
  as
  begin
    $if $$no_op $then
      null;
    $else
      logger.append_param(
        p_params => p_params,
        p_name   => p_name,
        p_val    => dbms_lob.substr(p_val, least(coalesce(p_length, 4000), 8000), 1));
    $end
  end append_param;

  procedure ins_logger_logs(
    p_logger_level in logger_logs.logger_level%type,
    p_text in varchar2 default null, -- Not using type since want to be able to pass in 32767 characters
    p_scope in logger_logs.scope%type default null,
    p_call_stack in logger_logs.call_stack%type default null,
    p_unit_name in logger_logs.unit_name%type default null,
    p_line_no in logger_logs.line_no%type default null,
    p_extra in logger_logs.extra%type default null,
    po_id out nocopy logger_logs.id%type,
    p_ref_id in logger_logs.ref_id%type default null
    )
  as
  begin
    begin_log;
    persist_log(p_logger_level, p_text, p_scope, p_call_stack, p_unit_name,
                p_line_no, p_extra, po_id, p_ref_id);
  end ins_logger_logs;

  function sprintf(
    p_str in varchar2,
    p_s1 in varchar2 default null,
    p_s2 in varchar2 default null,
    p_s3 in varchar2 default null,
    p_s4 in varchar2 default null,
    p_s5 in varchar2 default null,
    p_s6 in varchar2 default null,
    p_s7 in varchar2 default null,
    p_s8 in varchar2 default null,
    p_s9 in varchar2 default null,
    p_s10 in varchar2 default null)
    return varchar2
  as
    l_return varchar2(32767);
    l_pos pls_integer := 1;
    l_unnumbered_index pls_integer := 0;
    l_token varchar2(4);
    -- The code of a 4-byte character exceeds PLS_INTEGER.
    l_next number;
    l_digit number;

    function get_arg(p_index in pls_integer) return varchar2 is
    begin
      return case p_index
        when 1 then p_s1
        when 2 then p_s2
        when 3 then p_s3
        when 4 then p_s4
        when 5 then p_s5
        when 6 then p_s6
        when 7 then p_s7
        when 8 then p_s8
        when 9 then p_s9
        when 10 then p_s10
        else null
      end;
    end get_arg;

  begin
    -- Keep the formatter on PL/SQL's full VARCHAR2 limit so callers do not hit
    -- an avoidable VALUE_ERROR before the surrounding API or column boundary.
    -- Parse only the original format string. Appended argument values are never
    -- scanned again, preventing placeholders inside values from being expanded.
    -- Compare character codes. NLS_COMP=LINGUISTIC could match %S or other digits.
    while l_pos <= length(p_str) loop
      l_token := null;
      if ascii(substr(p_str, l_pos, 1)) = ascii('%') then
        l_next := ascii(substr(p_str, l_pos + 1, 1));
        l_digit := ascii(substr(p_str, l_pos + 2, 1)) - ascii('0');
        if l_next = ascii('%') then
          l_token := '%%';
          l_return := l_return || '%';
        elsif l_next = ascii('s') and l_digit = 1
            and ascii(substr(p_str, l_pos + 3, 1)) = ascii('0') then
          l_token := '%s10';
          l_return := l_return || get_arg(10);
        elsif l_next = ascii('s') and l_digit between 1 and 9 then
          l_token := '%s1';
          l_return := l_return || get_arg(l_digit);
        elsif l_next in (ascii('s'), ascii('d')) then
          l_token := '%s';
          l_unnumbered_index := l_unnumbered_index + 1;
          l_return := l_return || get_arg(l_unnumbered_index);
        end if;
      end if;

      if l_token is null then
        l_return := l_return || substr(p_str, l_pos, 1);
      end if;
      l_pos := l_pos + coalesce(length(l_token), 1);
    end loop;

    return l_return;

  end sprintf;

  function get_plugin_rec(
    p_logger_level in logger_logs.logger_level%type)
    return logger.rec_logger_log
  as
  begin

    if p_logger_level = logger.g_error then
      return g_plug_logger_log_error;
    end if;
    raise_application_error(-20000, 'get_plugin_rec: unsupported logger_level ' || p_logger_level);
  end get_plugin_rec;

  -- Autonomous transactions share the session correlation ID.
  procedure set_ref_id(p_ref_id in logger_logs.ref_id%type) is
  begin
    $if $$no_op $then
      null;
    $else
      g_ref_id := p_ref_id;
    $end
  end set_ref_id;

  -- Clear the default before reusing a pooled session.
  procedure clear_ref_id is
  begin
    $if $$no_op $then
      null;
    $else
      g_ref_id := null;
    $end
  end clear_ref_id;

  -- Compares bytes, so that similar patterns stay separate with NLS_COMP=LINGUISTIC.
  procedure remove_scope_filter(
    p_filter in out nocopy tab_scope_filter,
    p_pattern in varchar2)
  is
    l_kept tab_scope_filter;
  begin
    if p_pattern is null then
      return;
    end if;

    for i in 1 .. p_filter.count loop
      if utl_raw.cast_to_raw(p_filter(i)) <> utl_raw.cast_to_raw(p_pattern) then
        l_kept(l_kept.count + 1) := p_filter(i);
      end if;
    end loop;
    p_filter := l_kept;
  end remove_scope_filter;

  procedure deny_scope(p_scope in logger_logs.scope%type) is
  begin
    remove_scope_filter(g_scope_deny, lower(p_scope));
    g_scope_deny(g_scope_deny.count + 1) := lower(p_scope);
  end deny_scope;

  procedure allow_scope(p_scope in logger_logs.scope%type) is
  begin
    remove_scope_filter(g_scope_allow, lower(p_scope));
    g_scope_allow(g_scope_allow.count + 1) := lower(p_scope);
  end allow_scope;

  procedure unset_scope(p_scope in logger_logs.scope%type) is
  begin
    remove_scope_filter(g_scope_deny, lower(p_scope));
    remove_scope_filter(g_scope_allow, lower(p_scope));
  end unset_scope;

  procedure clear_scope_filters is
  begin
    g_scope_deny.delete;
    g_scope_allow.delete;
  end clear_scope_filters;

  procedure append_sensitive_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2)
  is
  begin
    -- Do not require the caller to pass a secret to Logger at all.
    append_param(p_params, p_name, '[REDACTED]');
  end append_sensitive_param;

  procedure exclude_apex_item(p_item_name in varchar2) is
    l_name varchar2(4000) := upper(trim(p_item_name));
  begin
    assert(l_name is not null, 'APEX item name is required');
    for i in 1 .. g_excluded_items.count loop
      if l_name = g_excluded_items(i) then return; end if;
    end loop;
    g_excluded_items.extend;
    g_excluded_items(g_excluded_items.last) := l_name;
  end exclude_apex_item;

  procedure begin_buffer(
    p_detail in varchar2 default 'TEXT',
    p_max_entries in pls_integer default 64)
  is
    l_detail varchar2(32767) := upper(trim(p_detail));
  begin
    $if $$no_op $then
      null;
    $else
      if in_plugin then
        raise_application_error(-20000, 'Cannot start the log buffer inside an error plugin');
      end if;
      assert(l_detail in ('TEXT', 'PARAMS'), 'Invalid buffer detail. Use TEXT or PARAMS.');
      assert(p_max_entries between 1 and 1000, 'Invalid buffer size. Use 1 to 1000 entries.');
      g_buffer_detail := null;
      g_history_started := null;
      -- Not guarded. After a recompilation of LOGGER_BUFFER, only an unhandled
      -- ORA-04068 lets the session use the package again.
      logger_buffer.start_capture(l_detail, p_max_entries);
      g_buffer_error := null;
      g_buffer_detail := l_detail;
    $end
  end begin_buffer;

  function buffer_snapshot return clob is
  begin
    $if $$no_op $then
      return null;
    $else
      if g_buffer_error is null then
        -- No active buffer, no history.
        if g_buffer_detail is null then
          return null;
        end if;
        return logger_buffer.snapshot;
      end if;
      return 'Buffered log history unavailable: ORA-' || to_char(abs(g_buffer_error), 'fm00000');
    $end
  exception
    when others then
      -- Usually called as an argument of log_error. Never replace that error.
      return 'Buffered log history unavailable: ORA-' || to_char(abs(sqlcode), 'fm00000');
  end buffer_snapshot;

  procedure discard_buffer is
  begin
    $if $$no_op $then
      null;
    $else
      if g_buffer_detail is not null then
        g_buffer_detail := null;
        logger_buffer.stop_capture;
      end if;
      g_buffer_error := null;
    $end
  exception
    when others then
      -- The recompilation that caused this has already discarded the history.
      g_buffer_error := null;
  end discard_buffer;

  procedure end_buffer is
  begin
    $if $$no_op $then
      null;
    $else
      if in_plugin then
        raise_application_error(-20000, 'Cannot stop the log buffer inside an error plugin');
      end if;
      discard_buffer;
    $end
  end end_buffer;

  procedure reset_session is
    l_empty rec_logger_log;
  begin
    -- Do not let a callback reset the active recursion guard or its record.
    if in_plugin then
      raise_application_error(-20000, 'Cannot reset Logger inside an error plugin');
    end if;
    g_ref_id := null;
    clear_scope_filters;
    g_timers.delete;
    g_timer_index.delete;
    g_log_id := null;
    g_last_status := null;
    g_last_error := null;
    g_failures := 0;
    g_plugin_strict := false;
    g_plug_logger_log_error := l_empty;
    gc_empty_tab_param.delete;
    g_excluded_items.delete;
    discard_buffer;
    $if $$no_op $then
    $else
      stop_history;
    $end
  end reset_session;

end logger;
/

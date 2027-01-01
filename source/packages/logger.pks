create or replace package logger
  authid definer
as
  -- This project uses the following MIT License:
  --
  -- The MIT License (MIT)
  --
  -- Copyright (c) 2026 Roland Detterbeck
  -- Copyright (c) 2015 OraOpenSource
  --
  -- Permission is hereby granted, free of charge, to any person obtaining a copy
  -- of this software and associated documentation files (the "Software"), to deal
  -- in the Software without restriction, including without limitation the rights
  -- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
  -- copies of the Software, and to permit persons to whom the Software is
  -- furnished to do so, subject to the following conditions:
  --
  -- The above copyright notice and this permission notice shall be included in all
  -- copies or substantial portions of the Software.
  --
  -- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  -- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  -- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
  -- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  -- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
  -- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
  -- SOFTWARE.


  -- TYPES
  type rec_param is record(
    name varchar2(255),
    val varchar2(32767));

  type tab_param is table of rec_param index by binary_integer;

  type rec_logger_log is record(
    id logger_logs.id%type,
    logger_level logger_logs.logger_level%type,
    text logger_logs.text%type,
    time_stamp logger_logs.time_stamp%type,
    scope logger_logs.scope%type,
    module logger_logs.module%type,
    action logger_logs.action%type,
    user_name logger_logs.user_name%type,
    client_identifier logger_logs.client_identifier%type,
    call_stack logger_logs.call_stack%type,
    unit_name logger_logs.unit_name%type,
    line_no logger_logs.line_no%type,
    extra logger_logs.extra%type,
    sid logger_logs.sid%type,
    client_info logger_logs.client_info%type,
    ref_id logger_logs.ref_id%type,
    error_code logger_logs.error_code%type
  );


  -- VARIABLES
  g_logger_version constant varchar2(10) := 'x.x.x'; -- Don't change this. Build script will replace with right version number
  g_logger_version_major constant pls_integer := 0; -- Don't change this. Build script will replace with right version number
  g_logger_version_minor constant pls_integer := 0; -- Don't change this. Build script will replace with right version number
  g_logger_version_patch constant pls_integer := 0; -- Don't change this. Build script will replace with right version number
  -- Deprecated. Historical namespace only. Logger no longer reads or writes it.
  g_context_name constant varchar2(128) := substrb(sys_context('USERENV','CURRENT_SCHEMA'), 1, 121) || '_LOGCTX';
  pragma deprecate(g_context_name, 'Logger no longer uses a global application context.');

  g_off constant number := 0;
  g_permanent constant number := 1;
  g_error constant number := 2;
  g_warning constant number := 4;
  g_information constant number := 8;
  g_debug constant number := 16;
  g_timing constant number := 32;
  g_sys_context constant number := 64;
  g_apex constant number := 128;

  -- Level names used in preferences and status output.
  g_off_name constant varchar2(30) := 'OFF';
  g_permanent_name constant varchar2(30) := 'PERMANENT';
  g_error_name constant varchar2(30) := 'ERROR';
  g_warning_name constant varchar2(30) := 'WARNING';
  g_information_name constant varchar2(30) := 'INFORMATION';
  g_debug_name constant varchar2(30) := 'DEBUG';
  g_timing_name constant varchar2(30) := 'TIMING';
  g_sys_context_name constant varchar2(30) := 'SYS_CONTEXT';
  g_apex_name constant varchar2(30) := 'APEX';

  -- Legacy variable only. An omitted P_PARAMS never reads this session state.
  gc_empty_tab_param tab_param;
  pragma deprecate(gc_empty_tab_param, 'Omit p_params or use a local logger.tab_param.');

  -- Item selections for log_apex_items.
  g_apex_item_type_all constant varchar2(30) := 'ALL'; -- Application items and page items
  g_apex_item_type_app constant varchar2(30) := 'APP'; -- All application items
  g_apex_item_type_page constant varchar2(30) := 'PAGE'; -- All page items
  -- To log items on a particular page, just enter the page number

  -- Reserved preference namespace.
  -- Note to developers: This is only for internal Logger code. Do not use this as part of your code.
  g_pref_type_logger constant logger_prefs.pref_type%type := 'LOGGER'; -- If this changes need to modify logger_prefs.sql as it has a dependancy.

  -- The trigger checks this flag before accepting writes from set_pref.
  function can_update_logger_prefs return boolean
    accessible by (trigger biu_logger_prefs);

  -- Read immediately after a log call. Nested plugin calls have their own
  -- IDs. On plugin exit, the outer error's ID is restored.
  function last_log_id return logger_logs.id%type;

  -- Session diagnostics contain no log text or exception messages.
  function last_log_status return varchar2;
  function last_log_error_code return number;
  function log_failure_count return number;
  procedure set_plugin_strict(p_enabled in boolean);

  -- Test-only declarations. Debug builds have no stable public API here.
  $if $$logger_debug $then
    function is_integer(p_str in varchar2)
      return boolean;

    function normalize_unit_name(p_unit_name in varchar2)
      return logger_logs.unit_name%type;

    procedure assert(
      p_condition in boolean,
      p_message in varchar2);

    function get_param_clob(p_params in logger.tab_param)
      return clob;

    -- Deprecated debug compatibility stub. Has no effect.
    procedure save_global_context(
      p_attribute in varchar2,
      p_value in varchar2,
      p_client_id in logger_prefs_by_client_id.client_id%type default null);
    pragma deprecate(save_global_context, 'Remove this call. Logger no longer stores context values.');

    function set_extra_with_params(
      p_extra in logger_logs.extra%type,
      p_params in tab_param)
      return logger_logs.extra%type;

    function get_sys_context(
      p_detail_level in varchar2 default 'USER', -- ALL, NLS, USER, INSTANCE
      p_vertical in boolean default false,
      p_show_null in boolean default false)
      return clob;

    function admin_security_check
      return boolean;

    function get_level_number(p_scope in logger_logs.scope%type default null)
      return number;

    function include_call_stack
      return boolean;

    function format_timer(p_elapsed in interval day to second) return varchar2;

    function date_text_format_base (
      p_date_start in date,
      p_date_stop  in date)
      return varchar2;

    procedure log_internal(
      p_text in varchar2,
      p_log_level in logger_logs.logger_level%type,
      p_scope in logger_logs.scope%type,
      p_extra in logger_logs.extra%type default null,
      p_include_callstack in boolean default false,
      p_params in tab_param default logger.tab_param(),
      p_ref_id in logger_logs.ref_id%type default null);
  $end

  -- PROCEDURES and FUNCTIONS

  -- Deprecated compatibility stub. Committed preferences need no manual refresh.
  procedure null_global_contexts;
  pragma deprecate(null_global_contexts, 'Remove this call. Logger refreshes preferences automatically.');

  function convert_level_char_to_num(
    p_level in varchar2)
    return number;

  function convert_level_num_to_char(
    p_level in logger_logs.logger_level%type)
    return varchar2;

  function date_text_format (
    p_date in date,
    p_date_stop in date default sysdate)
    return varchar2;

  function get_character_codes(
    p_string         in varchar2,
    p_show_common_codes   in boolean default true)
    return varchar2;

  procedure log_error(
    p_text   in varchar2 default null,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null);

  function log_error(
    p_text   in varchar2 default null,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type;

  procedure log_permanent(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null);

  function log_permanent(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type;

  procedure log_warning(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null);

  function log_warning(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type;

  procedure log_warn(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null);

  function log_warn(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type;

  procedure log_information(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null);

  function log_information(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type;

  procedure log_info(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null);

  function log_info(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type;

  procedure log(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null);

  function log(
    p_text   in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_extra in logger_logs.extra%type default null,
    p_params in tab_param default logger.tab_param(),
    p_ref_id in logger_logs.ref_id%type default null)
    return logger_logs.id%type;

  function get_cgi_env(
    p_show_null    in boolean default false)
    return clob;

  procedure log_userenv(
    p_detail_level in varchar2 default 'USER',-- ALL, NLS, USER, INSTANCE,
    p_show_null in boolean default false,
    p_scope in logger_logs.scope%type default null,
    p_level in logger_logs.logger_level%type default null);

  procedure log_cgi_env(
    p_show_null in boolean default false,
    p_scope in logger_logs.scope%type default null,
    p_level in logger_logs.logger_level%type default null);

  procedure log_character_codes(
    p_text in varchar2,
    p_scope in logger_logs.scope%type default null,
    p_show_common_codes in boolean default true,
    p_level in logger_logs.logger_level%type default null);

    procedure log_apex_items(
      p_text in varchar2 default 'Logged APEX Items: select * from logger_logs_apex_items where log_id = %s1',
      p_scope in logger_logs.scope%type default null,
      p_item_type in varchar2 default logger.g_apex_item_type_all,
      p_log_null_items in boolean default true,
      p_level in logger_logs.logger_level%type default null);

  -- 3.1.1 timers log at DEBUG and store TIMING. An explicit level controls both.
  procedure time_start(
    p_unit in logger_logs.unit_name%type,
    p_log_in_table in boolean default true,
    p_scope in logger_logs.scope%type default null,
    p_level in logger_logs.logger_level%type default null);

  procedure time_stop(
    p_unit in logger_logs.unit_name%type,
    p_scope in logger_logs.scope%type default null,
    p_level in logger_logs.logger_level%type default null);

  function time_stop(
    p_unit in logger_logs.unit_name%type,
    p_scope in logger_logs.scope%type default null,
    p_log_in_table in boolean default true,
    p_level in logger_logs.logger_level%type default null)
    return varchar2;

  function time_stop_seconds(
    p_unit in logger_logs.unit_name%type,
    p_scope in logger_logs.scope%type default null,
    p_log_in_table in boolean default true,
    p_level in logger_logs.logger_level%type default null)
    return number;

  function time_stop_ds_interval(
    p_unit in logger_logs.unit_name%type,
    p_scope in logger_logs.scope%type default null,
    p_log_in_table in boolean default true,
    p_level in logger_logs.logger_level%type default null)
    return interval day to second;

  procedure time_reset;

  function get_pref(
    p_pref_name in logger_prefs.pref_name%type,
    p_pref_type in logger_prefs.pref_type%type default logger.g_pref_type_logger)
    return varchar2;

  -- Set a built-in or custom preference.
  procedure set_pref(
    p_pref_type in logger_prefs.pref_type%type,
    p_pref_name in logger_prefs.pref_name%type,
    p_pref_value in logger_prefs.pref_value%type);

  -- Only custom preferences can be deleted.
  procedure del_pref(
    p_pref_type in logger_prefs.pref_type%type,
    p_pref_name in logger_prefs.pref_name%type);

  procedure purge(
    p_purge_after_days in varchar2 default null,
    p_purge_min_level  in varchar2  default null);

  procedure purge(
    p_purge_after_days in number default null,
    p_purge_min_level in number);

  procedure purge_all;

  procedure status(
    p_output_format  in varchar2 default null); -- SQL-DEVELOPER | HTTP | HTML | DBMS_OUTPUT

  procedure sqlplus_format;
  pragma deprecate(sqlplus_format, 'Run scripts/sqlplus_format.sql in the client.');

  procedure set_level(
    p_level in varchar2 default logger.g_debug_name,
    p_client_id in logger_prefs_by_client_id.client_id%type default null,
    p_include_call_stack in varchar2 default null,
    p_client_id_expire_hours in number default null
  );

  procedure unset_client_level(p_client_id in logger_prefs_by_client_id.client_id%type);

  procedure unset_client_level;

  procedure unset_client_level_all;

  -- Level for a scope and everything below it, in all sessions without an
  -- active client override. The longest matching scope wins.
  -- p_expire_hours: required. NULL keeps the rule until it is removed.
  procedure set_scope_level(
    p_scope in varchar2,
    p_level in varchar2,
    p_expire_hours in number);

  procedure unset_scope_level(p_scope in varchar2);

  procedure set_ref_id(p_ref_id in logger_logs.ref_id%type);
  procedure clear_ref_id;

  procedure deny_scope(p_scope in logger_logs.scope%type);
  procedure allow_scope(p_scope in logger_logs.scope%type);
  procedure unset_scope(p_scope in logger_logs.scope%type);
  procedure clear_scope_filters;

  -- Keeps recent log calls of this session in memory, including calls below
  -- the active level. Starts empty and replaces a running buffer.
  -- p_detail: TEXT or PARAMS.
  procedure begin_buffer(
    p_detail in varchar2 default 'TEXT',
    p_max_entries in pls_integer default 64);

  -- Readable history, oldest entry first. Does not clear the buffer.
  function buffer_snapshot return clob;

  -- Stops capturing and discards the history.
  procedure end_buffer;

  -- Clear request state only. The pool owns CLIENT_IDENTIFIER and transactions.
  procedure reset_session;
  procedure exclude_apex_item(p_item_name in varchar2);
  procedure append_sensitive_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2);


  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in varchar2);

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in number);

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in date);

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in timestamp);

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in timestamp with time zone);

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in timestamp with local time zone);

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name in varchar2,
    p_val in boolean);

  procedure append_param(
    p_params in out nocopy logger.tab_param,
    p_name   in varchar2,
    p_val    in clob,
    p_length in number default 4000);

  function ok_to_log(
    p_level in logger_logs.logger_level%type,
    p_scope in logger_logs.scope%type default null)
    return boolean;

  function ok_to_log(
    p_level in varchar2,
    p_scope in logger_logs.scope%type default null)
    return boolean;

  function tochar(
    p_val in number)
    return varchar2;

  function tochar(
    p_val in date)
    return varchar2;

  function tochar(
    p_val in timestamp)
    return varchar2;

  function tochar(
    p_val in timestamp with time zone)
    return varchar2;

  function tochar(
    p_val in timestamp with local time zone)
    return varchar2;

  function tochar(
    p_val in boolean)
    return varchar2;

  procedure ins_logger_logs(
    p_logger_level in logger_logs.logger_level%type,
    p_text         in varchar2 default null,
    p_scope        in logger_logs.scope%type default null,
    p_call_stack   in logger_logs.call_stack%type default null,
    p_unit_name    in logger_logs.unit_name%type default null,
    p_line_no      in logger_logs.line_no%type default null,
    p_extra        in logger_logs.extra%type default null,
    po_id          out nocopy logger_logs.id%type,
    p_ref_id       in logger_logs.ref_id%type default null
  );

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
    return varchar2;

  function get_plugin_rec(
    p_logger_level in logger_logs.logger_level%type)
    return logger.rec_logger_log;
  pragma deprecate(get_plugin_rec, 'Use the record passed to the plugin callback.');
end logger;
/

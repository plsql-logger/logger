set serveroutput on size unlimited
set feedback off
set verify off

@"&script_dir/lib/test_asserts_pkg.sql"

declare

  function unique_scope return varchar2 is
  begin
    return 'test_' || to_char(systimestamp, 'HH24MISS.FF6') || '_' || lower(dbms_random.string('x', 6));
  end unique_scope;

  procedure setup is
  begin
    logger.set_level(logger.g_debug);
    logger.clear_scope_filters;
    logger.time_reset;
    logger.clear_ref_id;
    dbms_session.set_identifier(null);
    logger.unset_client_level_all;
  end setup;

begin

  test_asserts.reset;
  setup;

  -- =========================================================================
  test_asserts.section('ok_to_log — level gate');
  -- =========================================================================

  logger.set_level(logger.g_error);
  test_asserts.check_true('ok_to_log false below threshold',  not logger.ok_to_log(logger.g_debug));
  test_asserts.check_true('ok_to_log true at threshold',          logger.ok_to_log(logger.g_error));
  test_asserts.check_true('ok_to_log true above threshold',       logger.ok_to_log(logger.g_permanent));

  logger.set_level(logger.g_debug);
  test_asserts.check_true('ok_to_log true at debug',              logger.ok_to_log(logger.g_debug));

  -- =========================================================================
  test_asserts.section('ok_to_log — scope filters');
  -- =========================================================================

  logger.deny_scope('myapp.payments%');
  test_asserts.check_true('deny_scope blocks matching scope',
    not logger.ok_to_log(logger.g_debug, 'myapp.payments.process'));
  test_asserts.check_true('deny_scope passes non-matching scope',
    logger.ok_to_log(logger.g_debug, 'myapp.orders.list'));
  test_asserts.check_true('deny_scope: null scope skips filter',
    logger.ok_to_log(logger.g_debug, null));

  logger.clear_scope_filters;
  logger.allow_scope('myapp.orders%');
  test_asserts.check_true('allow_scope passes matching scope',
    logger.ok_to_log(logger.g_debug, 'myapp.orders.list'));
  test_asserts.check_true('allow_scope blocks non-matching scope',
    not logger.ok_to_log(logger.g_debug, 'myapp.payments.process'));
  test_asserts.check_true('allow_scope: null scope skips filter',
    logger.ok_to_log(logger.g_debug, null));

  logger.deny_scope('myapp.orders.delete%');
  test_asserts.check_true('deny takes priority over allow',
    not logger.ok_to_log(logger.g_debug, 'myapp.orders.delete_all'));

  logger.unset_scope('myapp.orders.delete%');
  test_asserts.check_true('unset_scope removes deny pattern',
    logger.ok_to_log(logger.g_debug, 'myapp.orders.delete_all'));

  logger.clear_scope_filters;
  test_asserts.check_true('clear_scope_filters: previously blocked scope now passes',
    logger.ok_to_log(logger.g_debug, 'myapp.payments.process'));

  -- deny_scope is case-insensitive: stored as lower, matched as lower
  logger.deny_scope('MYAPP%');
  test_asserts.check_true('deny_scope case-insensitive',
    not logger.ok_to_log(logger.g_debug, 'myapp.orders'));
  logger.clear_scope_filters;

  -- =========================================================================
  test_asserts.section('log procedures — level gating');
  -- =========================================================================

  declare
    l_scope varchar2(100);
  begin
    setup;
    logger.set_level(logger.g_error);
    l_scope := unique_scope;
    logger.log('should not appear', l_scope);
    test_asserts.check_true('log: not logged below threshold', test_asserts.log_count(l_scope) = 0);

    logger.set_level(logger.g_debug);
    logger.log('should appear', l_scope);
    test_asserts.check_true('log: logged at threshold', test_asserts.log_count(l_scope) = 1);
  end;

  declare
    l_scope varchar2(100);
  begin
    setup;
    logger.set_level(logger.g_warning);
    l_scope := unique_scope;
    logger.log_information('should not appear', l_scope);
    test_asserts.check_true('log_information: not logged below threshold', test_asserts.log_count(l_scope) = 0);

    logger.set_level(logger.g_information);
    logger.log_information('should appear', l_scope);
    test_asserts.check_true('log_information: logged at threshold', test_asserts.log_count(l_scope) = 1);
  end;

  declare
    l_scope varchar2(100);
  begin
    setup;
    logger.set_level(logger.g_error);
    l_scope := unique_scope;
    logger.log_warning('should not appear', l_scope);
    test_asserts.check_true('log_warning: not logged below threshold', test_asserts.log_count(l_scope) = 0);

    logger.set_level(logger.g_warning);
    logger.log_warning('should appear', l_scope);
    test_asserts.check_true('log_warning: logged at threshold', test_asserts.log_count(l_scope) = 1);
  end;

  declare
    l_scope varchar2(100);
  begin
    setup;
    logger.set_level(logger.g_permanent);
    l_scope := unique_scope;
    logger.log_error('should not appear', l_scope);
    test_asserts.check_true('log_error: not logged below threshold', test_asserts.log_count(l_scope) = 0);
    logger.log_permanent('permanent always logs', l_scope);
    test_asserts.check_true('log_permanent: always logged', test_asserts.log_count(l_scope) = 1);
  end;

  -- =========================================================================
  test_asserts.section('log_error — call_stack always populated');
  -- =========================================================================

  declare
    l_scope varchar2(100);
    l_row   logger_logs%rowtype;
  begin
    setup;
    l_scope := unique_scope;
    begin
      raise_application_error(-20001, 'test error');
    exception
      when others then
        logger.log_error('caught', l_scope);
    end;
    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_true('log_error: logged',             l_row.id is not null);
    test_asserts.check_not_null('log_error: call_stack set', l_row.call_stack);
    test_asserts.check_eq('log_error: text is user p_text',  l_row.text, 'caught');
  end;

  -- =========================================================================
  test_asserts.section('function overloads — return id');
  -- =========================================================================

  declare
    l_scope varchar2(100);
    l_id    logger_logs.id%type;
  begin
    setup;
    l_scope := unique_scope;
    l_id := logger.log('fn overload test', l_scope);
    test_asserts.check_true('log function: returns non-null id', l_id is not null);
    test_asserts.check_true('log function: id exists in table',
      test_asserts.log_count(l_scope) = 1);
    l_scope := unique_scope;
    l_id := logger.log_info('info overload test', l_scope);
    test_asserts.check_eq('log_info function: returns its row', l_id, test_asserts.last_row(l_scope).id);
    test_asserts.check_eq('log_info function: level', test_asserts.last_row(l_scope).logger_level, logger.g_information);
  end;

  -- =========================================================================
  test_asserts.section('last_log_id');
  -- =========================================================================

  declare
    l_scope varchar2(100);
  begin
    setup;
    l_scope := unique_scope;
    logger.log('last_log_id test', l_scope);
    test_asserts.check_true('last_log_id set after log call', logger.last_log_id is not null);
    test_asserts.check_eq('last_log_id matches last row',
      to_char(logger.last_log_id),
      to_char(test_asserts.last_row(l_scope).id));
  end;

  -- =========================================================================
  test_asserts.section('set_ref_id / ref_id column');
  -- =========================================================================

  declare
    l_scope varchar2(100);
    l_row   logger_logs%rowtype;
  begin
    setup;
    l_scope := unique_scope;
    logger.set_ref_id('REF-001');
    logger.log('ref_id test', l_scope);
    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_eq('set_ref_id: ref_id stored', l_row.ref_id, 'REF-001');

    logger.clear_ref_id;
    l_scope := unique_scope;
    logger.log('after clear_ref_id', l_scope);
    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_null('clear_ref_id: ref_id null', l_row.ref_id);
  end;

  -- =========================================================================
  test_asserts.section('unit_name / line_no from utl_call_stack');
  -- =========================================================================

  declare
    l_scope varchar2(100);
    l_row   logger_logs%rowtype;
  begin
    setup;
    l_scope := unique_scope;
    logger.log('utl_call_stack test', l_scope);
    l_row := test_asserts.last_row(l_scope);
    test_asserts.check_not_null('unit_name populated by utl_call_stack', l_row.unit_name);
    test_asserts.check_not_null('line_no populated by utl_call_stack',   l_row.line_no);
  end;

  -- =========================================================================
  test_asserts.section('append_param');
  -- =========================================================================

  declare
    l_params logger.tab_param;
    l_null boolean;
  begin
    logger.append_param(l_params, 'str',  'hello');
    logger.append_param(l_params, 'num',  42);
    logger.append_param(l_params, 'dt',   to_date('2024-01-15', 'YYYY-MM-DD'));
    logger.append_param(l_params, 'bool_t', true);
    logger.append_param(l_params, 'bool_f', false);
    logger.append_param(l_params, 'bool_n', l_null);

    test_asserts.check_true('append_param: 6 entries', l_params.count = 6);
    test_asserts.check_eq('append_param varchar2',       l_params(1).val, 'hello');
    test_asserts.check_eq('append_param number',         l_params(2).val, '42');
    test_asserts.check_true('append_param date non-null', l_params(3).val is not null);
    test_asserts.check_eq('append_param boolean TRUE',   l_params(4).val, 'TRUE');
    test_asserts.check_eq('append_param boolean FALSE',  l_params(5).val, 'FALSE');
    test_asserts.check_null('append_param boolean NULL', l_params(6).val);
  end;

  declare
    l_params logger.tab_param;
    l_ts timestamp := timestamp '2024-01-15 13:14:15.123456';
    l_tz timestamp with time zone := timestamp '2024-01-15 13:14:15.123456 +05:30';
    l_local timestamp with local time zone := l_ts;
    l_day varchar2(40) := to_char(l_ts, 'DD-MON-YYYY');
  begin
    logger.append_param(l_params, 'ts', l_ts);
    logger.append_param(l_params, 'tz', l_tz);
    logger.append_param(l_params, 'local', l_local);
    test_asserts.check_true('append_param timestamp',
      l_params(1).val like l_day || ' 13:14:15:123456%', l_params(1).val);
    test_asserts.check_true('append_param timestamp with time zone',
      l_params(2).val like l_day || ' 13:14:15:123456% +05:30', l_params(2).val);
    test_asserts.check_true('append_param timestamp with local time zone',
      l_params(3).val like l_day || ' 13:14:15:123456% ' || upper(sessiontimezone), l_params(3).val);
  end;

  -- Keep SQL BOOLEAN syntax out of the 19c compilation path.
  $if dbms_db_version.version > 21 $then
    declare
      l_true boolean;
      l_false boolean;
      l_unknown boolean;
      l_params logger.tab_param;
      l_text varchar2(5);
    begin
      select true, false, cast(null as boolean), logger.tochar(true)
        into l_true, l_false, l_unknown, l_text from dual;
      test_asserts.check_eq('SQL BOOLEAN direct tochar', l_text, 'TRUE');
      test_asserts.check_eq('SQL BOOLEAN true', logger.tochar(l_true), 'TRUE');
      test_asserts.check_eq('SQL BOOLEAN false', logger.tochar(l_false), 'FALSE');
      test_asserts.check_null('SQL BOOLEAN unknown', logger.tochar(l_unknown));
      logger.append_param(l_params, 't', l_true);
      logger.append_param(l_params, 'f', l_false);
      logger.append_param(l_params, 'n', l_unknown);
      test_asserts.check_eq('SQL BOOLEAN parameter true', l_params(1).val, 'TRUE');
      test_asserts.check_eq('SQL BOOLEAN parameter false', l_params(2).val, 'FALSE');
      test_asserts.check_null('SQL BOOLEAN parameter unknown', l_params(3).val);
    end;
  $end

  -- CLOB — default length 4000, the most that 3.1.1 stored
  declare
    l_params logger.tab_param;
    l_clob   clob := rpad('x', 5000, 'x');
  begin
    logger.append_param(l_params, 'big', l_clob);
    test_asserts.check_true('append_param clob default 4000 chars', length(l_params(1).val) = 4000);
  end;

  -- CLOB — custom p_length
  declare
    l_params logger.tab_param;
    l_clob   clob := rpad('a', 2000, 'a');
  begin
    logger.append_param(l_params, 'big', l_clob, 100);
    test_asserts.check_true('append_param clob p_length=100', length(l_params(1).val) = 100);
  end;

  -- CLOB — hard cap 8000
  declare
    l_params logger.tab_param;
    l_clob   clob := rpad('b', 10000, 'b');
  begin
    logger.append_param(l_params, 'big', l_clob, 9999);
    test_asserts.check_true('append_param clob hard cap 8000', length(l_params(1).val) = 8000);
  end;

  -- CLOB — null p_length falls back to 4000
  declare
    l_params logger.tab_param;
    l_clob   clob := rpad('c', 5000, 'c');
  begin
    logger.append_param(l_params, 'big', l_clob, null);
    test_asserts.check_true('append_param clob null p_length defaults to 4000', length(l_params(1).val) = 4000);
  end;

  -- CLOB — zero or negative p_length stores an empty value
  declare
    l_params logger.tab_param;
  begin
    logger.append_param(l_params, 'zero', to_clob('text'), 0);
    logger.append_param(l_params, 'negative', to_clob('text'), -1);
    test_asserts.check_null('append_param clob p_length=0', l_params(1).val);
    test_asserts.check_null('append_param clob p_length=-1', l_params(2).val);
  end;

  -- CLOB — shorter than limit
  declare
    l_params logger.tab_param;
    l_clob   clob := 'short';
  begin
    logger.append_param(l_params, 'short', l_clob, 500);
    test_asserts.check_eq('append_param clob shorter than limit', l_params(1).val, 'short');
  end;

  -- =========================================================================
  test_asserts.section('timer procedures — basic flow');
  -- =========================================================================

  declare
    l_unit  varchar2(100) := unique_scope;
    l_scope varchar2(100) := unique_scope;
    l_row   logger_logs%rowtype;
  begin
    setup;
    -- Use p_level explicitly so this test exercises the timer procedures at DEBUG.
    logger.time_start(l_unit, p_scope => l_scope, p_level => logger.g_debug);

    select * into l_row
    from logger_logs
    where unit_name = upper(l_unit)
      and text like 'START:%'
    order by id desc
    fetch first 1 rows only;

    test_asserts.check_true('time_start: entry logged', l_row.id is not null);
    test_asserts.check_eq('time_start: level stored matches p_level',
      to_char(l_row.logger_level), to_char(logger.g_debug));
  end;

  -- time_stop / time_stop_seconds / time_stop_ds_interval
  declare
    l_unit varchar2(100) := unique_scope;
    l_str  varchar2(50);
    l_secs number;
    l_ds   interval day to second;
  begin
    setup;
    -- setup leaves the session at DEBUG (16); p_level => g_debug ensures
    -- ok_to_log passes for all start/stop calls.

    logger.time_start(l_unit, p_log_in_table => false, p_level => logger.g_debug);
    dbms_session.sleep(1);
    l_str := logger.time_stop(l_unit, p_log_in_table => false, p_level => logger.g_debug);
    test_asserts.check_not_null('time_stop fn: returns string', l_str);

    logger.time_start(l_unit, p_log_in_table => false, p_level => logger.g_debug);
    dbms_session.sleep(1);
    l_secs := logger.time_stop_seconds(l_unit, p_log_in_table => false, p_level => logger.g_debug);
    test_asserts.check_true('time_stop_seconds: >= 1', l_secs >= 1);

    logger.time_start(l_unit, p_log_in_table => false, p_level => logger.g_debug);
    dbms_session.sleep(1);
    l_ds := logger.time_stop_ds_interval(l_unit, p_log_in_table => false, p_level => logger.g_debug);
    test_asserts.check_true('time_stop_ds_interval: >= 1 second',
      extract(second from l_ds) >= 1 or extract(minute from l_ds) >= 1);
  end;

  -- p_level gate: not logged when logger level is below p_level
  declare
    l_unit  varchar2(100) := unique_scope;
    l_scope varchar2(100) := unique_scope;
    l_count pls_integer;
  begin
    setup;
    logger.set_level(logger.g_error);
    logger.time_start(l_unit, p_scope => l_scope, p_level => logger.g_timing);

    select count(1) into l_count from logger_logs where unit_name = upper(l_unit);
    test_asserts.check_true('time_start: not logged when level below p_level', l_count = 0);
  end;

  -- time_reset clears all running timer state
  declare
    l_unit varchar2(100) := unique_scope;
    l_str  varchar2(50);
  begin
    setup;
    logger.time_start(l_unit, p_log_in_table => false, p_level => logger.g_debug);
    logger.time_reset;
    l_str := logger.time_stop(l_unit, p_log_in_table => false, p_level => logger.g_debug);
    test_asserts.check_null('time_reset: time_stop returns null after reset', l_str);
  end;

  -- =========================================================================
  test_asserts.section('set_level / get_level_number');
  -- =========================================================================

  logger.set_level(logger.g_warning);
  test_asserts.check_eq('set_level: level pref reflects change',
    logger.get_pref('LEVEL'), logger.g_warning_name);

  logger.set_level(logger.g_debug);
  test_asserts.check_eq('set_level: back to debug',
    logger.get_pref('LEVEL'), logger.g_debug_name);

  begin
    logger.set_level('NONSENSE');
    test_asserts.fail('set_level: invalid level did not raise');
  exception
    when others then
      test_asserts.pass('set_level: invalid level raises exception');
  end;

  declare
    l_last logger_logs.id%type;
    l_count number;
  begin
    for r in (select column_value as name from table(sys.odcivarchar2list('SYS_CONTEXT', 'APEX'))) loop
      logger.set_level(logger.g_warning);
      select nvl(max(id), 0) into l_last from logger_logs;
      logger.set_level(r.name);
      test_asserts.check_eq('set_level: ' || r.name || ' maps to debug', logger.get_pref('LEVEL'), logger.g_debug_name);
      select count(*) into l_count from logger_logs where id > l_last and logger_level = logger.g_warning
        and text like 'Logger level: ' || r.name || ' is deprecated%';
      test_asserts.check_true('set_level: ' || r.name || ' logs a warning', l_count = 1, l_count);
    end loop;
  end;

  -- =========================================================================
  test_asserts.section('short names and character codes');
  -- =========================================================================

  declare
    l_scope varchar2(100) := unique_scope;
  begin
    setup;
    logger.log_warn('warn', l_scope);
    test_asserts.check_eq('log_warn: level', test_asserts.last_row(l_scope).logger_level, logger.g_warning);
    logger.log_info('info', l_scope);
    test_asserts.check_eq('log_info: level', test_asserts.last_row(l_scope).logger_level, logger.g_information);
    logger.log_character_codes('a' || chr(9), l_scope);
    test_asserts.check_eq('log_character_codes: level', test_asserts.last_row(l_scope).logger_level, logger.g_debug);
    test_asserts.check_true('log_character_codes: codes in EXTRA', instr(test_asserts.last_row(l_scope).extra, '97') > 0);
    test_asserts.check_true('get_character_codes: returns codes', instr(logger.get_character_codes('a'), '97') > 0);
  end;

  -- =========================================================================
  test_asserts.section('set_pref / get_pref');
  -- =========================================================================

  logger.set_pref('MY_APP', 'MY_KEY', 'my_val');
  test_asserts.check_eq('set_pref: custom pref stored', logger.get_pref('MY_KEY', 'MY_APP'), 'my_val');
  logger.del_pref('MY_APP', 'MY_KEY');
  test_asserts.check_null('del_pref: custom pref removed', logger.get_pref('MY_KEY', 'MY_APP'));
  begin
    logger.del_pref('logger', 'PURGE_AFTER_DAYS');
    test_asserts.fail('del_pref: Logger preference did not raise');
  exception
    when others then
      test_asserts.check_eq('del_pref: Logger preference rejected', sqlcode, -20001);
  end;
  test_asserts.check_not_null('del_pref: Logger preference kept', logger.get_pref('PURGE_AFTER_DAYS'));

  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '30');
  test_asserts.check_eq('set_pref: PURGE_AFTER_DAYS set',
    logger.get_pref('PURGE_AFTER_DAYS'), '30');

  begin
    logger.set_pref('LOGGER', 'DOES_NOT_EXIST', 'x');
    test_asserts.fail('set_pref: unknown pref did not raise');
  exception
    when others then
      test_asserts.pass('set_pref: unknown pref raises exception');
  end;

  begin
    logger.set_pref('LOGGER', 'INSTALL_SCHEMA', 'hack');
    test_asserts.fail('set_pref: read-only pref did not raise');
  exception
    when others then
      test_asserts.pass('set_pref: read-only pref raises exception');
  end;

  begin
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', 'not_a_number');
    test_asserts.fail('set_pref: non-numeric PURGE_AFTER_DAYS did not raise');
  exception
    when others then
      test_asserts.pass('set_pref: non-numeric PURGE_AFTER_DAYS raises exception');
  end;

  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_ERROR', '90');
  test_asserts.check_eq('set_pref: PURGE_AFTER_DAYS_ERROR accepted',
    logger.get_pref('PURGE_AFTER_DAYS_ERROR'), '90');

  declare
    type tab_varchar is table of varchar2(255) index by pls_integer;
    l_pref_names tab_varchar;
    l_pref_values tab_varchar;
  begin
    l_pref_names(1) := 'PURGE_AFTER_DAYS';
    l_pref_names(2) := 'PURGE_AFTER_DAYS_ERROR';
    l_pref_names(3) := 'PURGE_AFTER_DAYS_DEBUG';
    l_pref_names(4) := 'PURGE_AFTER_DAYS_INFORMATION';
    l_pref_names(5) := 'PURGE_AFTER_DAYS_WARNING';
    l_pref_names(6) := 'PURGE_AFTER_DAYS_TIMING';
    l_pref_names(7) := 'PURGE_AFTER_DAYS_SYS_CONTEXT';
    l_pref_names(8) := 'PURGE_AFTER_DAYS_APEX';
    l_pref_names(9) := 'PREF_BY_CLIENT_ID_EXPIRE_HOURS';

    l_pref_values(1) := '30';
    l_pref_values(2) := '90';
    l_pref_values(3) := '60';
    l_pref_values(4) := '60';
    l_pref_values(5) := '60';
    l_pref_values(6) := '60';
    l_pref_values(7) := '60';
    l_pref_values(8) := '60';
    l_pref_values(9) := '12';

    for i in 1 .. l_pref_names.count loop
      logger.set_pref('LOGGER', l_pref_names(i), l_pref_values(i));
      test_asserts.check_eq('set_pref: numeric pref accepted ' || l_pref_names(i),
        logger.get_pref(l_pref_names(i)),
        l_pref_values(i));
    end loop;
  end;

  -- set all per-level prefs to a benign large value so they don't affect purge test
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_ERROR',       '90');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_DEBUG',       '60');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_INFORMATION', '60');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_WARNING',     '60');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_TIMING',      '60');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_SYS_CONTEXT', '60');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_APEX',        '60');

  -- =========================================================================
  test_asserts.section('purge — per-level retention');
  -- =========================================================================

  declare
    l_scope_dbg_old varchar2(100) := unique_scope;
    l_scope_dbg_new varchar2(100) := unique_scope;
    l_scope_err     varchar2(100) := unique_scope;
    l_scope_dbg2    varchar2(100) := unique_scope;
  begin
    setup;

    -- Debug threshold = 2 days; p_purge_after_days = 30 (explicit override, applies as error fallback)
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_DEBUG', '2');
    -- Error has no level-specific pref: delete to force null so fallback to p_purge_after_days=30 applies
    delete from logger_prefs
    where pref_type = logger.g_pref_type_logger
      and pref_name = 'PURGE_AFTER_DAYS_ERROR';
    commit;

    insert into logger_logs (id, logger_level, text, scope, time_stamp)
    values (logger_logs_seq.nextval, logger.g_debug, 'old debug',
            l_scope_dbg_old,
            cast(trunc(cast(sys_extract_utc(systimestamp) as date)) - 3 as timestamp));
    insert into logger_logs (id, logger_level, text, scope, time_stamp)
    values (logger_logs_seq.nextval, logger.g_debug, 'new debug',
            l_scope_dbg_new,
            cast(trunc(cast(sys_extract_utc(systimestamp) as date)) - 1 as timestamp));
    insert into logger_logs (id, logger_level, text, scope, time_stamp)
    values (logger_logs_seq.nextval, logger.g_error, 'old error',
            l_scope_err,
            cast(trunc(cast(sys_extract_utc(systimestamp) as date)) - 10 as timestamp));
    commit;

    -- debug threshold: coalesce(2, 30)=2 → 3-day-old row deleted, 1-day-old kept
    -- error threshold: coalesce(null, 30)=30 → 10-day-old row kept
    logger.purge(p_purge_after_days => 30, p_purge_min_level => logger.g_error);

    test_asserts.check_true('purge: old debug row (3d > 2d) deleted',
      test_asserts.log_count(l_scope_dbg_old) = 0);
    test_asserts.check_true('purge: new debug row (1d < 2d) kept',
      test_asserts.log_count(l_scope_dbg_new) = 1);
    test_asserts.check_true('purge: old error row (10d < 30d fallback) kept',
      test_asserts.log_count(l_scope_err) = 1);

    -- p_purge_min_level=g_timing excludes debug (g_debug=16 < g_timing=32)
    insert into logger_logs (id, logger_level, text, scope, time_stamp)
    values (logger_logs_seq.nextval, logger.g_debug, 'old debug2',
            l_scope_dbg2,
            cast(trunc(cast(sys_extract_utc(systimestamp) as date)) - 3 as timestamp));
    commit;

    logger.purge(p_purge_after_days => 30, p_purge_min_level => logger.g_timing);

    test_asserts.check_true('purge p_purge_min_level=g_timing: debug row NOT purged (16 < 32)',
      test_asserts.log_count(l_scope_dbg2) = 1);

    delete from logger_logs
    where scope in (l_scope_dbg_old, l_scope_dbg_new, l_scope_err, l_scope_dbg2);
    commit;

    -- restore error pref
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_ERROR', '90');
  end;

  -- =========================================================================
  test_asserts.section('purge_all');
  -- =========================================================================

  declare
    l_scope varchar2(100) := unique_scope;
    l_count pls_integer;
  begin
    setup;
    logger.log('to be purged', l_scope);
    logger.log_permanent('to be kept', l_scope);
    logger.purge_all;

    select count(1) into l_count from logger_logs
    where logger_level > logger.g_permanent;

    test_asserts.check_true('purge_all: no non-permanent rows remain', l_count = 0);
    test_asserts.check_true('purge_all: permanent row kept', test_asserts.log_count(l_scope) = 1);
  end;

  -- =========================================================================
  test_asserts.section('client-level override');
  -- =========================================================================

  declare
    l_scope varchar2(100) := unique_scope;
  begin
    setup;
    logger.set_level(logger.g_error);
    dbms_session.set_identifier('test_client');
    logger.set_level(logger.g_debug, 'test_client');

    logger.log('client debug', l_scope);
    test_asserts.check_true('client override: debug logged despite global error level',
      test_asserts.log_count(l_scope) = 1);

    logger.unset_client_level('test_client');
    dbms_session.set_identifier(null);
    setup;
  end;

  -- =========================================================================
  test_asserts.section('version constants');
  -- =========================================================================

  test_asserts.check_true('g_logger_version_major is integer',
    logger.g_logger_version_major > 0);
  test_asserts.check_true('g_logger_version_minor is non-negative',
    logger.g_logger_version_minor >= 0);
  test_asserts.check_true('g_logger_version_patch is non-negative',
    logger.g_logger_version_patch >= 0);

  setup;
  test_asserts.section('date_text_format and UTC view age');
  test_asserts.check_true('date_text_format: one-argument call retains SYSDATE reference',
    logger.date_text_format(sysdate - 2) = '2 days ago');
  test_asserts.check_true('date_text_format: explicit reference is independent of current time',
    logger.date_text_format(date '2000-01-01', date '2000-01-03') = '2 days ago');

  declare
    l_start constant date := date '2023-01-01';
    procedure check_age(p_seconds number, p_text varchar2) is
      l_stop date := l_start + p_seconds / 86400;
    begin
      test_asserts.check_eq('past ' || p_seconds, logger.date_text_format(l_start, l_stop), p_text || ' ago');
      test_asserts.check_eq('future ' || p_seconds, logger.date_text_format(l_stop, l_start), 'in ' || p_text);
    end;
  begin
    test_asserts.check_eq('same instant', logger.date_text_format(l_start, l_start), '0 seconds ago');
    test_asserts.check_null('unknown date', logger.date_text_format(null, l_start));
    test_asserts.check_null('unknown reference', logger.date_text_format(l_start, null));
    check_age(1, '1 second');
    check_age(59, '59 seconds');
    check_age(60, '1 minute');
    check_age(90, '2 minutes');
    check_age(3599, '60 minutes');
    check_age(3600, '1 hour');
    check_age(86399, '24 hours');
    check_age(86400, '1 day');
    check_age(2 * 86400, '2 days');
    check_age(14 * 86400 - 1, '13 days');
    check_age(14 * 86400, '2 weeks');
    check_age(60 * 86400 - 1, '8 weeks');
    check_age(60 * 86400, '2 months');
    check_age(365 * 86400 - 1, '12 months');
    check_age(365 * 86400, '1 year');
    -- The decimal separator follows NLS_NUMERIC_CHARACTERS.
    check_age((date '2024-07-01' - l_start) * 86400, to_char(1.5, 'FM9D9') || ' years');
    check_age(731 * 86400, '2 years');
  end;

  declare
    l_scope varchar2(255) := unique_scope;
    l_age varchar2(20);
  begin
    logger.log('UTC view age probe', p_scope => l_scope);
    update logger_logs
       set time_stamp = sys_extract_utc(systimestamp) - interval '90' second
     where scope = l_scope;
    select v.time_ago into l_age
      from logger_logs_terse v
     where v.scope = l_scope;
    test_asserts.check_true('terse view: a 90-second-old UTC log is 2 minutes old',
      l_age = '2 minutes ago', 'actual=' || l_age);
    -- A retained pre-UTC wall-clock timestamp can appear ahead of UTC.
    update logger_logs set time_stamp = sys_extract_utc(systimestamp) + interval '2' hour
     where scope = l_scope;
    select time_ago into l_age from logger_logs_terse where scope = l_scope;
    test_asserts.check_eq('terse view: future legacy timestamp', l_age, 'in 2 hours');
    for r in (select 30 minutes, 0 short_view, 1 long_view from dual union all select 90, 0, 0 from dual) loop
      update logger_logs set time_stamp = sys_extract_utc(systimestamp) - numtodsinterval(r.minutes, 'MINUTE')
       where scope = l_scope;
      select (select count(*) from logger_logs_5_min where scope = l_scope) || '/' ||
             (select count(*) from logger_logs_60_min where scope = l_scope) into l_age from dual;
      test_asserts.check_eq('recent views: entry from ' || r.minutes || ' minutes ago',
        l_age, r.short_view || '/' || r.long_view);
    end loop;
    delete from logger_logs where scope = l_scope;
    commit;
  end;

  -- =========================================================================
  -- Summary
  -- =========================================================================

  setup;
  dbms_output.put_line('');
  dbms_output.put_line('Results: ' || test_asserts.pass_count || ' passed, ' || test_asserts.fail_count || ' failed.');

  if test_asserts.fail_count > 0 then
    raise_application_error(-20000, test_asserts.fail_count || ' test(s) failed');
  end if;

end;
/

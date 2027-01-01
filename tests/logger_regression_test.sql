whenever sqlerror exit failure rollback
whenever oserror exit failure rollback
set serveroutput on size unlimited
set feedback off
set verify off

@"&script_dir/lib/test_asserts_pkg.sql"

variable fga_available number
variable v_skip number
exec :fga_available := 0; :v_skip := 0;

-- CURRENT_SQL is populated only inside a fine-grained-auditing handler. This
-- probe makes the log_userenv('ALL') buffer regression reachable end to end.
@"&script_dir/sql/logger/cleanup_regression.sql"

create table logger_fga_probe(
  id number primary key,
  payload varchar2(10)
);

insert into logger_fga_probe values (1, 'probe');
commit;

-- Named procedure so format_error_backtrace includes schema.procedure in each
-- line. The regression block below increases recursion depth until the runtime
-- actually produces more than 4000 bytes of stack text.
create or replace procedure logger_deep_recurse_for_oversized_error_backtrace(p_depth in pls_integer) is
begin
  if p_depth > 0 then
    logger_deep_recurse_for_oversized_error_backtrace(p_depth - 1);
  else
    raise_application_error(-20042, 'deep stack regression ' || unistr('\03A9'));
  end if;
end;
/

create or replace procedure logger_deep_log_info(p_depth in pls_integer, p_scope in varchar2) is
begin
  if p_depth > 0 then
    logger_deep_log_info(p_depth - 1, p_scope);
  else
    logger.log_information('deep info regression', p_scope);
  end if;
end;
/

-- The qualified owner.package.procedure name exceeds LOGGER_LOGS.UNIT_NAME.
-- Creating it dynamically keeps the deliberately 125/127-character identifiers
-- readable while exercising the real UTL_CALL_STACK capture path.
declare
  l_package_name constant varchar2(128) := 'LOGGER_UNIT_NAME_' || rpad('X', 108, 'X');
  l_procedure_name constant varchar2(128) := 'LOG_FROM_LONG_UNIT_' || rpad('X', 108, 'X');
begin
  execute immediate
    'create or replace package ' || l_package_name || ' as ' ||
    'procedure ' || l_procedure_name || '; end;';
  execute immediate
    'create or replace package body ' || l_package_name || ' as ' ||
    'procedure ' || l_procedure_name || ' is begin ' ||
    'logger.log_information(''long unit name regression'', ''regression_long_unit_name''); ' ||
    'end; end;';
end;
/

create or replace procedure logger_fga_handler(
  p_object_schema in varchar2,
  p_object_name in varchar2,
  p_policy_name in varchar2)
authid definer
is
begin
  logger.log_userenv(
    p_detail_level => 'ALL',
    p_scope => 'regression_fga_current_sql');
end;
/

create or replace procedure logger_test_error_plugin(
  p_logger_log in logger.rec_logger_log)
is
  l_inner_id logger_logs.id%type;
  l_stored_id logger_logs.id%type;
  l_matches number;
begin
  -- Check the callback argument before the plugin can change the stored row.
  select count(*) into l_matches from logger_logs
   where id = p_logger_log.id
     and logger_level = p_logger_log.logger_level
     and time_stamp = p_logger_log.time_stamp
     and decode(text, p_logger_log.text, 1, 0) = 1
     and decode(scope, p_logger_log.scope, 1, 0) = 1
     and decode(module, p_logger_log.module, 1, 0) = 1
     and decode(action, p_logger_log.action, 1, 0) = 1
     and decode(user_name, p_logger_log.user_name, 1, 0) = 1
     and decode(client_identifier, p_logger_log.client_identifier, 1, 0) = 1
     and decode(call_stack, p_logger_log.call_stack, 1, 0) = 1
     and decode(unit_name, p_logger_log.unit_name, 1, 0) = 1
     and decode(line_no, p_logger_log.line_no, 1, 0) = 1
     and decode(sid, p_logger_log.sid, 1, 0) = 1
     and decode(client_info, p_logger_log.client_info, 1, 0) = 1
     and decode(ref_id, p_logger_log.ref_id, 1, 0) = 1
     and decode(error_code, p_logger_log.error_code, 1, 0) = 1
     and ((extra is null and p_logger_log.extra is null)
          or dbms_lob.compare(extra, p_logger_log.extra) = 0);
  test_asserts.check_true('callback matches stored row ' || p_logger_log.id, l_matches = 1);

  if p_logger_log.ref_id = 'plugin.match' then return; end if;
  if p_logger_log.text = 'recursive plugin outer' then
    test_asserts.check_true('plugin receives the outer ID on entry',
      logger.last_log_id = p_logger_log.id);
    l_inner_id := logger.log_error('recursive plugin inner', p_logger_log.scope);
    select id into l_stored_id from logger_logs
     where scope = p_logger_log.scope and text = 'recursive plugin inner';
    test_asserts.check_true('nested call exposes its own row ID inside the plugin',
      l_inner_id = l_stored_id and logger.last_log_id = l_inner_id and l_inner_id <> p_logger_log.id);
    test_asserts.check_true('recursive logging preserves the outer callback record',
      logger.get_plugin_rec(logger.g_error).id = p_logger_log.id
      and p_logger_log.text = 'recursive plugin outer'
      and dbms_lob.instr(p_logger_log.extra, 'outer-key: outer-value') > 0
      and dbms_lob.compare(logger.get_plugin_rec(logger.g_error).extra, p_logger_log.extra) = 0);
    update logger_logs set client_info = 'callback completed' where id = p_logger_log.id;
    return;
  end if;
  if p_logger_log.text = 'plugin during handler' then
    if nvl(p_logger_log.error_code, 0) <> -20032 then
      raise_application_error(-20033, 'wrong application error code');
    end if;
    commit; -- Must not end the caller's transaction.
    update logger_logs set text = 'should roll back' where id = p_logger_log.id;
  end if;
  raise_application_error(-20031, 'plugin regression failure');
end;
/

begin
  begin
    execute immediate q'~
      begin
        dbms_fga.add_policy(
          object_schema => user,
          object_name => 'LOGGER_FGA_PROBE',
          policy_name => 'LOGGER_FGA_CURRENT_SQL',
          audit_condition => null,
          audit_column => 'PAYLOAD',
          handler_schema => user,
          handler_module => 'LOGGER_FGA_HANDLER',
          enable => true,
          statement_types => 'SELECT');
      end;
    ~';
    :fga_available := 1;
  exception
    when others then
      if sqlcode not in (-6550, -1031, -439) then
        raise;
      end if;
  end;
end;
/

exec logger.set_level(logger.g_debug);

delete from logger_logs
where scope = 'regression_fga_current_sql';
commit;

select /* LOGGER_FGA_CURRENT_SQL_XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX */
  payload
from logger_fga_probe
where id = 1;

declare

  g_skip  pls_integer := 0;

  procedure skip_test(p_test in varchar2, p_detail in varchar2 default null) is
  begin
    g_skip := g_skip + 1;
    dbms_output.put_line('  SKIPPED: ' || p_test ||
      case when p_detail is not null then ' -- ' || p_detail end);
  end skip_test;

  function unique_scope return varchar2 is
  begin
    return 'regression_' || to_char(systimestamp, 'HH24MISS.FF6') || '_' || lower(dbms_random.string('x', 6));
  end unique_scope;

  procedure setup is
  begin
    logger.set_level(logger.g_debug);
    logger.clear_scope_filters;
    logger.time_reset;
    logger.clear_ref_id;
    dbms_session.set_identifier(null);
    logger.unset_client_level_all;
    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'NONE');
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '7');
    logger.set_pref('LOGGER', 'PREF_BY_CLIENT_ID_EXPIRE_HOURS', '12');
  end setup;

begin

  test_asserts.reset;
  setup;

  -- =========================================================================
  test_asserts.section('sprintf formatting matrix');
  -- =========================================================================

  test_asserts.check_eq('sprintf: %s1 does not corrupt %s10',
    logger.sprintf('%s1|%s10|%s2', 'one', 'two', null, null, null, null, null, null, null, 'ten'),
    'one|ten|two');

  test_asserts.check_eq('sprintf: all numbered placeholders',
    logger.sprintf('%s1|%s2|%s3|%s4|%s5|%s6|%s7|%s8|%s9|%s10',
      '1', '2', '3', '4', '5', '6', '7', '8', '9', '10'),
    '1|2|3|4|5|6|7|8|9|10');

  test_asserts.check_eq('sprintf: repeated and adjacent numbered placeholders',
    logger.sprintf('%s2%s1%s2', 'A', 'B'),
    'BAB');

  test_asserts.check_eq('sprintf: sequential unnumbered placeholders',
    logger.sprintf('%s|%s|%s', 'one', 'two', 'three'),
    'one|two|three');

  test_asserts.check_eq('sprintf: numbered and unnumbered placeholders remain independent',
    logger.sprintf('%s2|%s|%s1|%s', 'one', 'two'),
    'two|one|one|two');

  test_asserts.check_eq('sprintf: literal percent escape',
    logger.sprintf('100%%|%s1', 'done'),
    '100%|done');

  test_asserts.check_eq('sprintf: %d shares the order of %s as in 3.1.1',
    logger.sprintf('%s has %d rows in %s', 'T', '5', 'S'),
    'T has 5 rows in S');

  declare
    l_comp varchar2(64);
    l_sort varchar2(64);
  begin
    select max(case parameter when 'NLS_COMP' then value end),
           max(case parameter when 'NLS_SORT' then value end)
      into l_comp, l_sort from nls_session_parameters;
    dbms_session.set_nls('nls_comp', 'LINGUISTIC');
    dbms_session.set_nls('nls_sort', 'BINARY_CI');
    test_asserts.check_eq('sprintf: linguistic comparison keeps %S literal',
      logger.sprintf('%SystemRoot% is %s', 'A'), '%SystemRoot% is A');
    dbms_session.set_nls('nls_comp', l_comp);
    dbms_session.set_nls('nls_sort', l_sort);
  end;

  declare
    l_scn logger_logs_5_min.scn%type;
    l_scn_hour logger_logs_60_min.scn%type;
  begin
    select max(scn) into l_scn from logger_logs_5_min;
    select max(scn) into l_scn_hour from logger_logs_60_min;
    test_asserts.check_true('recent-log views keep the 3.1.1 column SCN', true);
  end;

  test_asserts.check_eq('sprintf: percent tokens inside values remain literal',
    logger.sprintf('%s1|%s2|%s3|%s4', '100%', '%%', '%s', '%s10'),
    '100%|%%|%s|%s10');

  test_asserts.check_eq('sprintf: numbered tokens inside values are not re-expanded',
    logger.sprintf('%s10|%s1', '%s2', 'two', null, null, null, null, null, null, null, '%s1'),
    '%s1|%s2');

  -- =========================================================================
  test_asserts.section('automatically captured unit name exceeds 255 bytes');
  -- =========================================================================

  declare
    l_package_name constant varchar2(128) := 'LOGGER_UNIT_NAME_' || rpad('X', 108, 'X');
    l_procedure_name constant varchar2(128) := 'LOG_FROM_LONG_UNIT_' || rpad('X', 108, 'X');
    l_unit_name logger_logs.unit_name%type;
  begin
    setup;
    delete from logger_logs where scope = 'regression_long_unit_name';
    commit;

    execute immediate 'begin ' || l_package_name || '.' || l_procedure_name || '; end;';

    select max(unit_name) keep (dense_rank last order by id)
      into l_unit_name
      from logger_logs
     where scope = 'regression_long_unit_name';

    test_asserts.check_true('long unit name: log row is not silently lost', l_unit_name is not null);
    test_asserts.check_true('long unit name: stored value fits 255 bytes', lengthb(l_unit_name) <= 255);
    test_asserts.check_eq('long unit name: procedure suffix is preserved',
      substr(l_unit_name, -length(l_procedure_name)), upper(l_procedure_name));
  end;

  test_asserts.check_eq('sprintf: null and unused arguments',
    logger.sprintf('[%s1][%s2]', null, 'two', 'unused'),
    '[][two]');

  test_asserts.check_eq('sprintf: quotes backslashes Unicode and newlines are literal',
    logger.sprintf('%s1|%s2|%s3|%s4', q'[O'Reilly]', q'[C:\temp\file]', unistr('\03A9'), 'line1' || chr(10) || 'line2'),
    q'[O'Reilly|C:\temp\file|]' || unistr('\03A9') || '|line1' || chr(10) || 'line2');

  -- A 4-byte character has a code above the PLS_INTEGER range.
  begin
    test_asserts.check_eq('sprintf: emoji directly after placeholders',
      logger.sprintf('%s' || to_char(unistr('\D83D\DE00')) || '%' || to_char(unistr('\D83D\DE00')), 'OK'),
      'OK' || to_char(unistr('\D83D\DE00')) || '%' || to_char(unistr('\D83D\DE00')));
  exception when others then
    test_asserts.fail('sprintf: emoji directly after placeholders', sqlerrm);
  end;

  declare
    l_id logger_logs.id%type;
    l_client varchar2(64) := sys_context('userenv', 'client_identifier');
    l_sort varchar2(64);
  begin
    select value into l_sort from nls_session_parameters where parameter = 'NLS_SORT';
    logger.set_level('DEBUG', 'RegClient');
    logger.set_level('ERROR', 'regclient');
    dbms_session.set_identifier('RegClient');
    dbms_session.set_nls('nls_sort', 'BINARY_CI');
    dbms_session.set_nls('nls_comp', 'LINGUISTIC');
    begin
      l_id := logger.log('client probe');
      logger.set_level('INFORMATION', 'RegClient');
      logger.unset_client_level('RegClient');
    exception when others then
      test_asserts.fail('client levels: linguistic comparison', sqlerrm);
    end;
    dbms_session.set_nls('nls_comp', 'BINARY');
    dbms_session.set_nls('nls_sort', l_sort);
    dbms_session.set_identifier(l_client);
    test_asserts.check_true('client levels: linguistic comparison keeps the log entry', l_id is not null);
    select max(logger_level) into l_client from logger_prefs_by_client_id where client_id = 'regclient';
    test_asserts.check_eq('client levels: another spelling keeps its own level', l_client, 'ERROR');
    logger.unset_client_level('RegClient');
    logger.unset_client_level('regclient');
  end;

  declare
    l_sort varchar2(64);
    l_plain varchar2(255);
    l_accent varchar2(255);
    l_level varchar2(255);
    c_accent constant varchar2(20) := unistr('REG_M\00DCLLER');
  begin
    select value into l_sort from nls_session_parameters where parameter = 'NLS_SORT';
    dbms_session.set_nls('nls_sort', 'ESTONIAN');
    begin
      logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'LOG_TEST_PLUGIN');
    exception when others then
      test_asserts.fail('plugin names: Estonian sorting', sqlerrm);
    end;
    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'NONE');
    dbms_session.set_nls('nls_sort', 'BINARY_AI');
    dbms_session.set_nls('nls_comp', 'LINGUISTIC');
    begin
      logger.set_pref('APP', 'REG_MULLER', 'ONE');
      logger.set_pref('APP', c_accent, 'TWO');
      l_plain := logger.get_pref('REG_MULLER', 'APP');
      l_accent := logger.get_pref(c_accent, 'APP');
      logger.del_pref('APP', c_accent);
      logger.set_level(unistr('D\00C9BUG'));
    exception when others then
      test_asserts.fail('preferences: linguistic comparison', sqlerrm);
    end;
    dbms_session.set_nls('nls_comp', 'BINARY');
    dbms_session.set_nls('nls_sort', l_sort);
    test_asserts.check_eq('preferences: similar names keep their own values', l_plain || ',' || l_accent, 'ONE,TWO');
    test_asserts.check_eq('preferences: deleting one name keeps the similar one', logger.get_pref('REG_MULLER', 'APP'), 'ONE');
    logger.del_pref('APP', 'REG_MULLER');
    logger.del_pref('APP', c_accent);
    select pref_value into l_level from logger_prefs where pref_type = 'LOGGER' and pref_name = 'LEVEL';
    test_asserts.check_eq('set_level: stores the exact level name', l_level, 'DEBUG');
    logger.set_level('DEBUG');
  end;

  declare
    type t_prefs is table of logger_prefs%rowtype;
    l_before t_prefs;
    l_after t_prefs;
    l_sort varchar2(64);
    l_values varchar2(4000);
  begin
    select value into l_sort from nls_session_parameters where parameter = 'NLS_SORT';
    select * bulk collect into l_before from logger_prefs where pref_type = 'LOGGER' order by pref_name;
    dbms_session.set_nls('nls_sort', 'BINARY_AI');
    dbms_session.set_nls('nls_comp', 'LINGUISTIC');
    begin
      logger.set_pref('LOGGER', 'INCLUDE_CALL_STACK', 'true');
      logger.set_pref('LOGGER', 'LOGGER_DEBUG', 'false');
      logger.set_pref('LOGGER', 'PROTECT_ADMIN_PROCS', 'true');
      logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', unistr('N\00D3NE'));
      logger.set_pref(unistr('L\00D3GGER'), unistr('PURGE_MIN_L\00C9VEL'), unistr('D\00C9BUG'));
      logger.set_pref('LOGGER', unistr('PURGE_AFTER_D\00C1YS'), '7');
    exception when others then
      test_asserts.fail('system preferences: linguistic comparison', sqlerrm);
    end;
    begin
      logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', unistr('ST\00D6RUNG'));
      test_asserts.fail('system preferences: accented plugin name refused');
    exception when others then
      test_asserts.check_true('system preferences: accented plugin name refused',
        sqlerrm like '%invalid plugin procedure name%');
    end;
    dbms_session.set_nls('nls_comp', 'BINARY');
    dbms_session.set_nls('nls_sort', l_sort);
    select listagg(pref_name || '=' || pref_value, ',') within group (order by pref_name) into l_values
      from logger_prefs where pref_type = 'LOGGER'
       and pref_name in ('INCLUDE_CALL_STACK', 'LOGGER_DEBUG', 'PLUGIN_FN_ERROR',
         'PROTECT_ADMIN_PROCS', 'PURGE_AFTER_DAYS', 'PURGE_MIN_LEVEL');
    test_asserts.check_eq('system preferences: linguistic comparison stores exact values', l_values,
      'INCLUDE_CALL_STACK=TRUE,LOGGER_DEBUG=FALSE,PLUGIN_FN_ERROR=NONE,'
        || 'PROTECT_ADMIN_PROCS=TRUE,PURGE_AFTER_DAYS=7,PURGE_MIN_LEVEL=DEBUG');
    select * bulk collect into l_after from logger_prefs where pref_type = 'LOGGER' order by pref_name;
    test_asserts.check_eq('system preferences: linguistic comparison adds no rows', l_after.count, l_before.count);
    begin
      logger.set_pref('LOGGER', 'INCLUDE_CALL_STACK', 'true');
      test_asserts.fail('system preferences: binary comparison still refuses lower case');
    exception when others then
      test_asserts.check_true('system preferences: binary comparison still refuses lower case',
        sqlerrm like '%must be TRUE or FALSE%');
    end;
    delete from logger_prefs where pref_name in (unistr('PURGE_MIN_L\00C9VEL'), unistr('PURGE_AFTER_D\00C1YS'));
    for i in 1 .. l_before.count loop
      if l_before(i).pref_name in ('INCLUDE_CALL_STACK', 'LOGGER_DEBUG', 'PLUGIN_FN_ERROR',
        'PROTECT_ADMIN_PROCS', 'PURGE_AFTER_DAYS', 'PURGE_MIN_LEVEL') then
        logger.set_pref('LOGGER', l_before(i).pref_name, l_before(i).pref_value);
      end if;
    end loop;
    commit;
  end;

  declare
    l_sort varchar2(64);
    l_result varchar2(4000);
    l_patterns sys.odcivarchar2list := sys.odcivarchar2list('reg-a', 'reg.a', 'reg1a', 'regpaa',
      to_char(unistr('regp\00E4a')), 'regpza');
  begin
    select value into l_sort from nls_session_parameters where parameter = 'NLS_SORT';
    for i in 1 .. l_patterns.count loop
      logger.deny_scope(l_patterns(i));
      logger.deny_scope(l_patterns(i));
    end loop;
    dbms_session.set_nls('nls_sort', 'BINARY_AI');
    dbms_session.set_nls('nls_comp', 'LINGUISTIC');
    begin
      logger.unset_scope('regpaa');
      for i in 1 .. l_patterns.count loop
        if logger.ok_to_log('ERROR', l_patterns(i)) then
          l_result := l_result || 'logged:' || i || ' ';
        end if;
      end loop;
    exception when others then
      l_result := sqlerrm;
    end;
    dbms_session.set_nls('nls_comp', 'BINARY');
    dbms_session.set_nls('nls_sort', l_sort);
    test_asserts.check_eq('scope filters: survive a change of NLS_SORT', l_result, null);
    test_asserts.check_true('scope filters: unset_scope removes only the exact pattern',
      logger.ok_to_log('ERROR', 'regpaa') and not logger.ok_to_log('ERROR', l_patterns(5)));
    logger.clear_scope_filters;
  end;

  declare
    l_sort varchar2(64);
    l_result varchar2(4000);
    l_level logger_prefs.pref_value%type := logger.get_pref('LEVEL');
  begin
    select value into l_sort from nls_session_parameters where parameter = 'NLS_SORT';
    logger.time_reset;
    logger.set_level('ERROR');
    logger.time_start('nls-before');
    logger.time_start('nls-stopped');
    dbms_session.set_nls('nls_sort', 'BINARY_CI');
    dbms_session.set_nls('nls_comp', 'LINGUISTIC');
    begin
      logger.time_stop('nls-stopped');
      if logger.time_stop('nls-stopped') is not null then l_result := l_result || 'stopped timer still active '; end if;
      logger.time_start('nls-after');
      if logger.time_stop('nls-after') is null then l_result := l_result || 'nls-after '; end if;
      if logger.time_stop_seconds('nls-before') is null then l_result := l_result || 'nls-before '; end if;
      logger.time_start('nls-back');
      logger.time_start('Nls-Case');
      if logger.time_stop('NLS-CASE') is null then l_result := l_result || 'nls-case '; end if;
    exception when others then
      l_result := sqlerrm;
    end;
    dbms_session.set_nls('nls_comp', 'BINARY');
    dbms_session.set_nls('nls_sort', l_sort);
    if logger.time_stop('nls-back') is null then l_result := l_result || 'nls-back '; end if;
    test_asserts.check_eq('timers: survive a change of NLS_SORT and NLS_COMP', l_result, null);

    -- Two names that become equal are one timer with the latest start.
    l_result := null;
    logger.time_reset;
    logger.time_start('nls-same');
    logger.time_start('NLS-SAME');
    dbms_session.sleep(1);
    logger.time_start('nls-same');
    dbms_session.set_nls('nls_sort', 'BINARY_CI');
    dbms_session.set_nls('nls_comp', 'LINGUISTIC');
    if nvl(logger.time_stop_seconds('NLS-SAME'), 9) >= 1 then l_result := l_result || 'not the latest start '; end if;
    logger.time_start('nls-other');
    dbms_session.set_nls('nls_sort', 'GERMAN');
    dbms_session.set_nls('nls_comp', 'BINARY');
    if logger.time_stop('NLS-SAME') is not null or logger.time_stop('nls-same') is not null then
      l_result := l_result || 'stopped timer is back ';
    end if;
    dbms_session.set_nls('nls_sort', l_sort);
    test_asserts.check_eq('timers: names that become equal are one timer', l_result, null);

    -- Here the later entry wins. The older one must not stay active and indent others.
    logger.time_reset;
    logger.time_start('nls-same');
    logger.time_start('NLS-SAME');
    dbms_session.set_nls('nls_sort', 'BINARY_CI');
    dbms_session.set_nls('nls_comp', 'LINGUISTIC');
    logger.time_stop('nls-same');
    dbms_session.set_nls('nls_comp', 'BINARY');
    dbms_session.set_nls('nls_sort', l_sort);
    logger.time_start('nls-control', p_level => logger.g_error);
    select max(text) into l_result from logger_logs where id = logger.last_log_id;
    test_asserts.check_eq('timers: a merged timer leaves nothing behind', l_result, 'START: nls-control');
    logger.time_reset;
    logger.set_level(l_level);
  end;

  declare
    l_sort varchar2(64);
    l_client varchar2(64) := sys_context('userenv', 'client_identifier');
    l_custom logger_prefs.pref_type%type := unistr('L\00D3GGER');
    l_level logger_prefs.pref_value%type := logger.get_pref('LEVEL');
    l_status varchar2(30);
    l_count number;
    l_value logger_prefs.pref_value%type;
  begin
    select value into l_sort from nls_session_parameters where parameter = 'NLS_SORT';
    logger.set_pref(l_custom, 'LEVEL', 'MY_VALUE');
    logger.set_pref(l_custom, 'PURGE_MIN_LEVEL', 'MY_VALUE');
    commit;
    dbms_session.clear_identifier;
    dbms_session.set_nls('nls_sort', 'BINARY_AI');
    dbms_session.set_nls('nls_comp', 'LINGUISTIC');
    begin
      logger.log_error('nls-custom-type', 'nls-custom-type');
      l_status := logger.last_log_status;
      logger.purge(p_purge_after_days => '36500');
      logger.set_level(l_level);
    exception when others then
      l_status := substr(sqlerrm, 1, 30);
    end;
    dbms_session.set_nls('nls_comp', 'BINARY');
    dbms_session.set_nls('nls_sort', l_sort);
    if l_client is not null then dbms_session.set_identifier(l_client); end if;
    select count(*) into l_count from logger_logs where scope = 'nls-custom-type';
    l_value := logger.get_pref('LEVEL', l_custom);
    logger.del_pref(l_custom, 'LEVEL');
    logger.del_pref(l_custom, 'PURGE_MIN_LEVEL');
    delete from logger_logs where scope = 'nls-custom-type';
    commit;
    test_asserts.check_eq('custom type similar to LOGGER: error is logged', l_count, 1);
    test_asserts.check_true('custom type similar to LOGGER: purge and set_level work, status ' || l_status,
      l_status not like 'ORA-%');
    test_asserts.check_eq('custom type similar to LOGGER: set_level keeps its value', l_value, 'MY_VALUE');
  end;

  test_asserts.check_true('sprintf: output at 32767 characters succeeds',
    length(logger.sprintf(rpad('x', 32765, 'x') || '%s', 'yz')) = 32767);

  begin
    declare
      l_too_long varchar2(32767);
    begin
      l_too_long := logger.sprintf(rpad('x', 32766, 'x') || '%s', 'yz');
      test_asserts.fail('sprintf: output beyond 32767 characters did not raise');
    end;
  exception
    when value_error then
      test_asserts.pass('sprintf: output beyond 32767 characters raises VALUE_ERROR');
  end;

  -- =========================================================================
  test_asserts.section('log_userenv detail levels');
  -- =========================================================================

  declare
    l_scope varchar2(100) := unique_scope;
    l_extra logger_logs.extra%type;

    procedure check_detail(p_detail varchar2, p_present varchar2, p_absent varchar2 default null) is
      l_present boolean;
      l_absent boolean;
    begin
      logger.log_userenv(p_detail_level => p_detail, p_scope => l_scope || p_detail);
      select extra into l_extra from logger_logs where scope = lower(l_scope || p_detail);
      l_present := regexp_like(l_extra, '^' || p_present || ' *: .', 'm');
      l_absent := p_absent is null or not regexp_like(l_extra, '^' || p_absent || ' *:', 'm');
      test_asserts.check_true('log_userenv: detail level ' || p_detail, l_present and l_absent,
        dbms_lob.substr(l_extra, 200, 1));
    end check_detail;
  begin
    check_detail('ALL', 'SESSIONID', 'POLICY_INVOKER');
    check_detail('NLS', 'NLS_SORT', 'SESSION_USER');
    check_detail('USER', 'SESSION_USER', 'NLS_SORT');
    check_detail('INSTANCE', 'DB_NAME', 'SESSION_USER');
    logger.log_userenv(p_show_null => true, p_scope => l_scope || 'nulls');
    select extra into l_extra from logger_logs where scope = lower(l_scope || 'nulls');
    test_asserts.check_true('log_userenv: values without content on request',
      regexp_like(l_extra, '^PROXY_USER *:', 'm'), dbms_lob.substr(l_extra, 200, 1));
  end;

  -- =========================================================================
  test_asserts.section('log_userenv FGA current SQL');
  -- =========================================================================

  if :fga_available = 1 then
    test_asserts.check_true('log_userenv: FGA CURRENT_SQL longer than 100 characters is logged',
      test_asserts.log_count('regression_fga_current_sql') = 1,
      'FGA handler did not create exactly one log row');

    declare
      l_marker_count pls_integer;
      l_max_extra_length pls_integer;
    begin
      select count(1), max(dbms_lob.getlength(extra))
      into l_marker_count, l_max_extra_length
      from logger_logs
      where scope = 'regression_fga_current_sql'
        and dbms_lob.instr(extra, 'LOGGER_FGA_CURRENT_SQL_') > 0;

      test_asserts.check_true('log_userenv: full CURRENT_SQL value reaches EXTRA',
        l_marker_count = 1 and l_max_extra_length > 100,
        'CURRENT_SQL marker missing or value was truncated');
    end;
  else
    skip_test('log_userenv: FGA CURRENT_SQL coverage',
      'DBMS_FGA is not executable by this test owner or not part of this edition');
  end if;

  -- =========================================================================
  test_asserts.section('log_error oversized backtrace');
  -- =========================================================================

  declare
    l_scope varchar2(100) := unique_scope;
    l_depth pls_integer := 150;
    l_combined_length pls_integer;
    l_logger_error number;
    l_row_count pls_integer;
    l_stack_bytes pls_integer;
    l_error_marker_count pls_integer;
    l_triggered boolean := false;
  begin
    while l_depth <= 600 and not l_triggered loop
      begin
        logger_deep_recurse_for_oversized_error_backtrace(l_depth);
      exception
        when others then
          l_combined_length := lengthb(
            dbms_utility.format_error_stack || chr(10) ||
            dbms_utility.format_error_backtrace);

          if l_combined_length > 4000 then
            l_triggered := true;

            begin
              logger.log_error('oversized stack regression', l_scope);
            exception
              when others then
                l_logger_error := sqlcode;
            end;
          else
            l_depth := l_depth + 25;
          end if;
      end;
    end loop;

    if l_triggered then
      test_asserts.pass('log_error: test generated more than 4000 stack bytes');

      test_asserts.check_true('log_error: oversized stack does not propagate a logger error',
        l_logger_error is null,
        'logger raised SQLCODE ' || l_logger_error);

      select count(1), max(lengthb(call_stack)),
        sum(case when instr(call_stack, 'ORA-20042') > 0 then 1 else 0 end)
      into l_row_count, l_stack_bytes, l_error_marker_count
      from logger_logs
      where scope = l_scope;

      test_asserts.check_true('log_error: oversized stack is persisted once',
        l_row_count = 1,
        'found ' || l_row_count || ' rows');

      test_asserts.check_true('log_error: stored stack fits within 4000 bytes',
        l_stack_bytes <= 4000,
        'stored ' || l_stack_bytes || ' bytes');

      test_asserts.check_true('log_error: retained prefix contains the original error',
        l_error_marker_count = 1,
        'ORA-20042 was lost during truncation');
    else
      test_asserts.fail('log_error: oversized stack truncation path',
        'not reached: only ' || l_combined_length ||
        ' bytes at max tested depth ' || (l_depth - 25) ||
        '; the test must be revised for this runtime');
    end if;
  end;

  -- =========================================================================
  test_asserts.section('log_information oversized call stack');
  -- =========================================================================

  declare
    l_scope varchar2(100) := unique_scope;
    l_row logger_logs%rowtype;
  begin
    setup;

    -- Deep enough for a stack of more than 4000 bytes.
    logger_deep_log_info(150, l_scope);

    select *
    into l_row
    from logger_logs
    where scope = l_scope
    order by id desc
    fetch first 1 rows only;

    test_asserts.check_eq('log_information: text retained on oversized stack',
      l_row.text,
      'deep info regression');
    test_asserts.check_true('log_information: stack is cut at 4000 bytes',
      lengthb(l_row.call_stack) between 3900 and 4000,
      'stored ' || lengthb(l_row.call_stack) || ' bytes');
    test_asserts.check_true('log_information: oversized stack is persisted once',
      test_asserts.log_count(l_scope) = 1,
      'found ' || test_asserts.log_count(l_scope) || ' rows');
  end;

  -- =========================================================================
  test_asserts.section('numeric LOGGER preferences');
  -- =========================================================================

  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '7.3');
  test_asserts.check_eq('set_pref: decimal PURGE_AFTER_DAYS is ceiled',
    logger.get_pref('PURGE_AFTER_DAYS'), '8');

  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '7.0');
  test_asserts.check_eq('set_pref: zero fraction is not rounded up',
    logger.get_pref('PURGE_AFTER_DAYS'), '7');

  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '1.05');
  test_asserts.check_eq('set_pref: decimal with leading fractional zeros is ceiled',
    logger.get_pref('PURGE_AFTER_DAYS'), '2');

  begin
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '0');
    test_asserts.fail('set_pref: zero PURGE_AFTER_DAYS did not raise');
  exception
    when others then
      test_asserts.pass('set_pref: zero PURGE_AFTER_DAYS raises');
  end;

  begin
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '-1');
    test_asserts.fail('set_pref: negative PURGE_AFTER_DAYS did not raise');
  exception
    when others then
      test_asserts.pass('set_pref: negative PURGE_AFTER_DAYS raises');
  end;

  begin
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '1.5a');
    test_asserts.fail('set_pref: malformed PURGE_AFTER_DAYS 1.5a did not raise');
  exception
    when others then
      test_asserts.check_true('set_pref: malformed PURGE_AFTER_DAYS 1.5a raises Logger validation error',
        instr(sqlerrm, 'must be a number or decimal value') > 0,
        sqlerrm);
  end;

  begin
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '1.a');
    test_asserts.fail('set_pref: malformed PURGE_AFTER_DAYS 1.a did not raise');
  exception
    when others then
      test_asserts.check_true('set_pref: malformed PURGE_AFTER_DAYS 1.a raises Logger validation error',
        instr(sqlerrm, 'must be a number or decimal value') > 0,
        sqlerrm);
  end;

  begin
    logger.set_pref('LOGGER', 'PREF_BY_CLIENT_ID_EXPIRE_HOURS', '0');
    test_asserts.fail('set_pref: zero PREF_BY_CLIENT_ID_EXPIRE_HOURS did not raise');
  exception
    when others then
      test_asserts.pass('set_pref: zero PREF_BY_CLIENT_ID_EXPIRE_HOURS raises');
  end;

  setup;

  -- =========================================================================
  test_asserts.section('timer state after level changes');
  -- =========================================================================

  declare
    l_unit   varchar2(100) := unique_scope;
    l_result varchar2(50);
  begin
    setup;
    logger.set_level(logger.g_debug);
    logger.time_start(l_unit, p_log_in_table => false, p_level => logger.g_debug);
    logger.set_level(logger.g_error);
    l_result := logger.time_stop(l_unit, p_log_in_table => false, p_level => logger.g_debug);

    test_asserts.check_true('time_stop returns elapsed value after level lowered',
      l_result is not null,
      'timer state was lost before stop');

    l_result := logger.time_stop(l_unit, p_log_in_table => false, p_level => logger.g_debug);
    test_asserts.check_true('time_stop deletes timer state after stop',
      l_result is null,
      'timer entry still exists after stop');
  end;

  -- =========================================================================
  test_asserts.section('timer key length matches public API');
  -- =========================================================================

  declare
    type tab_varchar is table of varchar2(255) index by pls_integer;
    l_units tab_varchar;
    l_result varchar2(50);
  begin
    setup;
    l_units(1) := rpad('A', 100, 'A');
    l_units(2) := rpad('B', 101, 'B');
    l_units(3) := rpad('C', 255, 'C');
    l_units(4) := rpad(unistr('\03A9'), 120, unistr('\03A9'));

    for i in 1 .. l_units.count loop
      begin
        logger.time_start(l_units(i), p_log_in_table => false, p_level => logger.g_debug);
        l_result := logger.time_stop(l_units(i), p_log_in_table => false, p_level => logger.g_debug);
        test_asserts.check_true('timer key accepted at test index ' || i,
          l_result is not null,
          'timer state missing for unit length ' || length(l_units(i)));

        l_result := logger.time_stop(l_units(i), p_log_in_table => false, p_level => logger.g_debug);
        test_asserts.check_true('timer key cleaned up at test index ' || i,
          l_result is null,
          'timer entry still exists for unit length ' || length(l_units(i)));
      exception
        when others then
          test_asserts.fail('timer key length regression at test index ' || i,
            'length=' || length(l_units(i)) || ' sqlcode=' || sqlcode);
      end;
    end loop;
  end;

  -- =========================================================================
  test_asserts.section('set_level reports the stack flag for client overrides only');
  -- =========================================================================

  declare
    l_global_stack logger_prefs.pref_value%type;
    l_stack logger_prefs.pref_value%type;
    l_text logger_logs.text%type;
  begin
    setup;
    select pref_value into l_global_stack from logger_prefs
     where pref_type = 'LOGGER' and pref_name = 'INCLUDE_CALL_STACK';
    logger.set_level(logger.g_debug_name,
      p_include_call_stack => case l_global_stack when 'TRUE' then 'FALSE' else 'TRUE' end);
    select text into l_text from logger_logs where id = logger.last_log_id;
    select pref_value into l_stack from logger_prefs
     where pref_type = 'LOGGER' and pref_name = 'INCLUDE_CALL_STACK';
    test_asserts.check_eq('global set_level leaves INCLUDE_CALL_STACK unchanged', l_stack, l_global_stack);
    test_asserts.check_true('global message omits the ignored flag',
      l_text like 'Log level set to DEBUG for client_id: <global> by %');

    logger.set_level(logger.g_debug_name, 'stack_flag_probe', 'FALSE', 1);
    select text into l_text from logger_logs where id = logger.last_log_id;
    logger.unset_client_level('stack_flag_probe');
    test_asserts.check_true('client message reports the stored flag',
      l_text like '%client_id: stack_flag_probe, include_call_stack=FALSE by %');
  exception when others then
    logger.unset_client_level('stack_flag_probe');
    raise;
  end;

  -- =========================================================================
  test_asserts.section('set_level TIMING remains functional (not remapped to DEBUG)');
  -- =========================================================================

  declare
    l_unit  varchar2(100) := unique_scope;
    l_scope varchar2(100) := unique_scope;
  begin
    setup;
    logger.set_level(logger.g_timing_name);

    test_asserts.check_eq('set_level(TIMING) stores TIMING not DEBUG',
      logger.get_pref('LEVEL'), logger.g_timing_name);

    logger.time_start(l_unit, p_scope => l_scope);
    logger.time_stop(l_unit, p_scope => l_scope);

    test_asserts.check_true('time_stop logs to table when level is TIMING',
      test_asserts.log_count(l_scope, 'START:%') = 1
      and test_asserts.log_count(l_scope, 'STOP :%') = 1,
      'no timing row found — set_level(TIMING) was remapped to DEBUG');
  end;

  -- =========================================================================
  test_asserts.section('plugin disabled state');
  -- =========================================================================

  declare
    l_scope varchar2(100) := unique_scope;
  begin
    setup;
    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'NONE');

    begin
      raise_application_error(-20001, 'regression plugin disabled');
    exception
      when others then
        logger.log_error('plugin disabled main error', l_scope);
    end;

    test_asserts.check_true('PLUGIN_FN_ERROR=NONE logs only the requested error',
      test_asserts.log_count(l_scope) = 1,
      'unexpected plugin error rows for scope ' || l_scope);

    test_asserts.check_true('PLUGIN_FN_ERROR=NONE does not log missing plugin procedure',
      test_asserts.log_count(l_scope, 'Error l_plugin_fn does not have value%') = 0);
  end;

  -- Store the skip counter (a plain local variable, unlike the pass/fail
  -- counts in test_asserts, which persist on their own for the session) in
  -- a bind variable before closing the first block.
  :v_skip := g_skip;
end;
/

-- Keep the nested cleanup include beside its calling block for both clients.
@"&script_dir/sql/logger/test_committed_level.sql"

-- Separate top-level calls to prevent ORA-04021 lock timeouts on the LOGGER package
exec logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', user || '.LOGGER_TEST_ERROR_PLUGIN');
exec logger_configure;

declare
  g_skip  pls_integer := :v_skip;

  function unique_scope return varchar2 is
  begin
    return 'regression_' || to_char(systimestamp, 'HH24MISS.FF6') || '_' || lower(dbms_random.string('x', 6));
  end unique_scope;

  procedure setup is
  begin
    logger.set_level(logger.g_debug);
    logger.clear_scope_filters;
    logger.time_reset;
    logger.clear_ref_id;
    dbms_session.set_identifier(null);
    logger.unset_client_level_all;
    -- Note: PLUGIN_FN_ERROR is managed outside this block, do not clear it here during the test
    logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '7');
    logger.set_pref('LOGGER', 'PREF_BY_CLIENT_ID_EXPIRE_HOURS', '12');
  end setup;

begin
  setup;
  savepoint before_plugin_pref;
  logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'NONE');
  logger.log_error('pending plugin disable', unique_scope);
  test_asserts.check_true('caller sees its pending plugin disable', logger.last_log_status = 'STORED');
  rollback to before_plugin_pref;
  logger.log_error('rollback restored plugin', unique_scope);
  test_asserts.check_true('rollback restores committed callback', logger.last_log_error_code = -20031);

  -- =========================================================================
  test_asserts.section('recursive plugin log IDs');

  declare
    l_scope varchar2(100) := unique_scope;
    l_returned_id logger_logs.id%type;
    l_outer_id logger_logs.id%type;
    l_params logger.tab_param;
  begin
    setup;
    logger.append_param(l_params, 'outer-key', 'outer-value');
    l_returned_id := logger.log_error('recursive plugin outer', l_scope, 'outer extra', l_params);
    rollback;
    select id into l_outer_id from logger_logs
     where scope = l_scope and text = 'recursive plugin outer' and client_info = 'callback completed';
    test_asserts.check_true('function returns the outer ID after recursive logging',
      l_returned_id = l_outer_id);
    test_asserts.check_true('last_log_id is restored after recursive logging',
      logger.last_log_id = l_outer_id);
    test_asserts.check_true('plugin writes exactly one nested error',
      test_asserts.log_count(l_scope) = 2);
  end;

  -- =========================================================================
  test_asserts.section('plugin exception cleanup');
  -- =========================================================================

  declare
    l_scope1 varchar2(100) := unique_scope;
    l_scope2 varchar2(100) := unique_scope;
    l_outer_id logger_logs.id%type;
    l_returned_id number;
    l_before number := logger.log_failure_count;
    l_trace varchar2(32767);
    l_rows number;
  begin
    setup;
    savepoint before_plugin;
    begin
      raise_application_error(-20032, 'application error');
    exception when others then
      l_trace := dbms_utility.format_error_backtrace;
      logger.log_error('plugin during handler', l_scope1);
      test_asserts.check_true('application exception and backtrace survive failed plugin',
        sqlcode = -20032 and dbms_utility.format_error_backtrace = l_trace);
    end;
    rollback to before_plugin;
    select id into l_outer_id from logger_logs where scope = l_scope1 and error_code = -20032
      and text = 'plugin during handler';
    test_asserts.check_true('plugin failure preserves the outer procedure ID',
      logger.last_log_id = l_outer_id and logger.last_log_status = 'PLUGIN_FAILED'
      and logger.last_log_error_code = -20031);
    l_returned_id := logger.log_error('second failure', l_scope2);
    test_asserts.check_true('function returns the main ID and guard resets',
      l_returned_id = logger.last_log_id and logger.last_log_error_code = -20031
      and logger.log_failure_count = l_before + 2);
    test_asserts.check_true('each plugin failure stores one extra row, as in 3.1.1',
      test_asserts.log_count(l_scope1) = 2 and test_asserts.log_count(l_scope2) = 2);
    select count(*) into l_rows from logger_logs
     where scope = l_scope1 and logger_level = logger.g_error and error_code = -20031
       and text like 'Exception in plugin procedure: %' and instr(text, 'ORA-20031') > 0
       and instr(call_stack, 'ORA-20031') > 0
       and regexp_like(extra, 'Logger\.id: ' || l_outer_id || '\s')
       and instr(extra, 'Plugin Function: ') > 0;
    test_asserts.check_true('the extra row names the plugin, its error and the original entry', l_rows = 1);
    logger.log_error('failure without scope');
    test_asserts.check_true('scope-less failure is isolated',
      logger.last_log_id is not null and logger.last_log_error_code = -20031);
    logger.set_plugin_strict(true);
    begin
      logger.log_error('strict plugin', l_scope1);
      test_asserts.fail('strict mode did not propagate the plugin error');
    exception when others then
      test_asserts.check_true('strict mode preserves original plugin error and main ID',
        sqlcode = -20031 and logger.last_log_id is not null and logger.last_log_status = 'PLUGIN_FAILED');
    end;
    logger.reset_session;
    test_asserts.check_true('reset clears callback data', logger.get_plugin_rec(logger.g_error).id is null);
    logger.log_error('after strict mode');
    test_asserts.check_true('reset restores isolated plugin mode and the guard', logger.last_log_error_code = -20031);
  end;

  -- =========================================================================
  test_asserts.section('PLUGIN_FN_ERROR identifier length validation');
  -- =========================================================================

  declare
    l_long_name varchar2(255) := rpad('PLUGINPKG', 128, 'P') || '.ON_ERROR';
    l_invalid_name varchar2(255) := rpad('PLUGINPKG', 129, 'P') || '.ON_ERROR';
    l_single_name varchar2(255) := 'LOGGER_TEST_ERROR_PLUGIN';
    l_stored_name varchar2(255);
    l_code pls_integer;
  begin
    setup;
    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', l_long_name);
    select pref_value
      into l_stored_name
      from logger_prefs
     where pref_type = 'LOGGER'
       and pref_name = 'PLUGIN_FN_ERROR';

    test_asserts.check_eq('PLUGIN_FN_ERROR accepts 128-byte identifier segments',
      l_stored_name,
      l_long_name);

    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'NONE');

    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'schema1.pkg1.on_error');
    test_asserts.check_eq('PLUGIN_FN_ERROR accepts schema.package.procedure',
      upper(logger.get_pref('PLUGIN_FN_ERROR')), 'SCHEMA1.PKG1.ON_ERROR');
    for bad in (select column_value name from table(sys.odcivarchar2list('a.b.c.d', 'a..c', 'a.b.', '.b.c'))) loop
      begin
        logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', bad.name);
        test_asserts.fail('PLUGIN_FN_ERROR rejects ' || bad.name);
      exception
        when others then
          test_asserts.check_true('PLUGIN_FN_ERROR rejects ' || bad.name,
            instr(sqlerrm, 'invalid plugin procedure name') > 0, sqlerrm);
      end;
    end loop;

    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', l_single_name);
    l_code := null;

    logger.log_error('standalone plugin name regression', unique_scope);
    l_code := logger.last_log_error_code;

    test_asserts.check_true('PLUGIN_FN_ERROR accepts standalone procedure names',
      l_code = -20031,
      'expected -20031, got ' || coalesce(to_char(l_code), '<null>'));

    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'NONE');

    begin
      logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', l_invalid_name);
      test_asserts.fail('PLUGIN_FN_ERROR rejects 129-byte identifier segments');
    exception
      when others then
        test_asserts.check_true('PLUGIN_FN_ERROR rejects 129-byte identifier segments with validation error',
          instr(sqlerrm, 'invalid plugin procedure name') > 0,
          sqlerrm);
    end;

    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'NONE');
  end;

  -- =========================================================================
  test_asserts.section('log_error callback and persisted content');
  declare
    procedure probe(p_label varchar2, p_text varchar2, p_extra clob default null) is
      l_scope varchar2(100) := unique_scope;
      l_id number;
      l_row logger_logs%rowtype;
      l_expected clob := p_extra;
    begin
      l_id := logger.log_error(p_text, upper(l_scope), p_extra, p_ref_id => 'plugin.match');
      test_asserts.check_true(p_label || ' callback completed',
        logger.last_log_status = 'STORED' and logger.get_plugin_rec(logger.g_error).id = l_id);
      select * into l_row from logger_logs where id = l_id and scope = l_scope;
      if lengthb(p_text) > 4000 then
        if p_extra is null then
          l_expected := p_text;
        else
          l_expected := p_extra || chr(10) || chr(10) ||
            '*** Content moved from TEXT column ***' || chr(10) || p_text;
        end if;
        test_asserts.check_eq(p_label || ' placeholder', l_row.text, 'Text moved to EXTRA column');
      else
        test_asserts.check_true(p_label || ' inline text', l_row.text = p_text);
      end if;
      test_asserts.check_true(p_label || ' complete EXTRA',
        (l_row.extra is null and l_expected is null) or dbms_lob.compare(l_row.extra, l_expected) = 0);
    end;
  begin
    setup;
    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', user || '.LOGGER_TEST_ERROR_PLUGIN');
    probe('4000 bytes', rpad('x', 4000, 'x'));
    probe('overflow', rpad('x', 5000, 'x'));
    probe('overflow with existing CLOB', rpad('x', 5000, 'x'), to_clob(rpad('a', 32000, 'a')));
    probe('multibyte boundary', rpad('x', 3999, 'x') || unistr('\03A9'), 'original');
  end;

  test_asserts.section('log_error plugin record text truncation');
  -- =========================================================================

  declare
    l_scope varchar2(100) := unique_scope;
    l_code pls_integer;
  begin
    setup;
    logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', user || '.LOGGER_TEST_ERROR_PLUGIN');

    logger.log_error(rpad('plugin overflow regression ', 4100, 'x'), l_scope);
    l_code := logger.last_log_error_code;

    test_asserts.check_true('log_error: plugin path preserves the original plugin exception',
      l_code = -20031,
      'expected -20031, got ' || coalesce(to_char(l_code), '<null>'));

    test_asserts.check_true('log_error: long source text is normalized before plugin dispatch',
      test_asserts.log_count(l_scope, 'Text moved to EXTRA column') = 1,
      'long error text was not normalized before the plugin record was built');

    test_asserts.check_true('long text adds only the row for the failed plugin',
      test_asserts.log_count(l_scope) = 2);
  end;

  -- =========================================================================
  -- Summary
  -- =========================================================================

  setup;
  dbms_output.put_line('');
  dbms_output.put_line('Results: ' || test_asserts.pass_count || ' passed, ' || test_asserts.fail_count ||
    ' failed, ' || g_skip || ' skipped.');

end;
/

begin
  if :fga_available = 1 then
    execute immediate q'~
      begin
        dbms_fga.drop_policy(
          object_schema => user,
          object_name => 'LOGGER_FGA_PROBE',
          policy_name => 'LOGGER_FGA_CURRENT_SQL');
      end;
    ~';
  end if;
end;
/

-- Clean up before a failed assertion terminates the client.
@"&script_dir/sql/logger/cleanup_regression.sql"

begin
  if test_asserts.fail_count > 0 then
    raise_application_error(-20000, test_asserts.fail_count || ' test(s) failed');
  end if;
end;
/

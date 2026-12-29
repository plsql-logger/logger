-- Dedicated test owner. Exercise the same session across request boundaries.
set serveroutput on size unlimited
declare
  c_a constant varchar2(64) := 'TEST_A_' || rawtohex(sys_guid());
  c_b constant varchar2(64) := 'TEST_B_' || rawtohex(sys_guid());
  l_stack varchar2(5);
  l_expiry logger_prefs.pref_value%type;
  l_restore_expiry boolean := false;
  l_level varchar2(20);
  l_count number;
  l_id number;
  l_names owa.vc_arr;
  l_values owa.vc_arr;
  l_params logger.tab_param;
  procedure verify(p_ok boolean, p_note varchar2) is
  begin
    if p_ok then return; end if;
    raise_application_error(-20151, p_note);
  end;
  procedure reject_write(p_statement varchar2) is
  begin
    execute immediate 'begin logger.' || p_statement || '; end;';
    raise_application_error(-20151, 'Writable session state: ' || p_statement);
  exception when others then
    if sqlcode <> -6550 then raise; end if;
  end;
  procedure check_transactions is
    l_target varchar2(20) := case when l_level = 'ERROR' then 'DEBUG' else 'ERROR' end;
    function committed_pref(p_name varchar2, p_type varchar2 default 'LOGGER') return varchar2 is
      pragma autonomous_transaction;
      l_value logger_prefs.pref_value%type;
    begin
      select max(pref_value) into l_value from logger_prefs
       where pref_type = p_type and pref_name = p_name;
      rollback;
      return l_value;
    end;
  begin
    savepoint before_prefs;
    logger.set_pref('TEST', c_a, 'pending');
    verify(logger.get_pref(c_a, 'TEST') = 'pending', 'caller sees pending preference');
    verify(committed_pref(c_a, 'TEST') is null, 'other transaction sees no pending preference');
    logger.set_pref('LOGGER', 'LEVEL', l_target);
    verify(committed_pref('LEVEL') = l_target, 'level commits independently');
    rollback to before_prefs;
    verify(logger.get_pref(c_a, 'TEST') is null, 'caller rollback removes custom preference');
    verify(logger.get_pref('LEVEL') = l_target, 'level survives caller rollback');
    -- The autonomous change waits for a row lock of its own caller.
    delete from logger_prefs where pref_type='LOGGER' and pref_name='LEVEL';
    begin
      logger.set_level(l_target);
      raise_application_error(-20151, 'level change ignored the caller lock');
    exception when others then
      if sqlcode <> -60 then raise; end if;
    end;
    rollback to before_prefs;
    verify(logger.get_pref('LEVEL') = l_target, 'level unchanged after the deadlock');
    dbms_output.put_line('Preference transaction checks passed');
  exception when others then
    rollback;
    raise;
  end;
  procedure check_stack(p_expected number) is
    l_row_id number;
    l_rows number;
  begin
    l_row_id := logger.log_warning('stack probe');
    select count(call_stack) into l_rows from logger_logs where id = l_row_id;
    verify(l_row_id is not null and l_rows = p_expected, 'effective stack setting');
  end;
  procedure check_committed_stack is
    pragma autonomous_transaction;
  begin
    check_stack(1);
    rollback;
  end;
  procedure restore_expiry is
  begin
    logger.set_pref('LOGGER','PREF_BY_CLIENT_ID_EXPIRE_HOURS',l_expiry);
    commit;
    l_restore_expiry := false;
  end;
  procedure cleanup is
  begin
    dbms_session.clear_identifier;
    logger.reset_session;
    if l_restore_expiry then restore_expiry; end if;
    if l_stack is not null and l_level is not null then
      logger.set_pref('LOGGER','INCLUDE_CALL_STACK',l_stack);
      commit;
      logger.set_level(l_level);
    end if;
    logger.unset_client_level(c_a);
    logger.unset_client_level(c_b);
  end;
begin
  -- Save the real global values even when the session has an override.
  select max(case pref_name when 'LEVEL' then pref_value end),
         max(case pref_name when 'INCLUDE_CALL_STACK' then pref_value end),
         max(case pref_name when 'PREF_BY_CLIENT_ID_EXPIRE_HOURS' then pref_value end)
    into l_level, l_stack, l_expiry from logger_prefs where pref_type='LOGGER';
  verify(l_level is not null and l_stack is not null and l_expiry is not null, 'missing initial settings');
  check_transactions;
  -- A 3.1.1 row can still contain APEX, even though SET_LEVEL now maps it to DEBUG.
  insert into logger_prefs_by_client_id(client_id,logger_level,include_call_stack,created_date,expiry_date)
    values(c_a,'APEX','FALSE',sysdate,sysdate+1);
  commit;
  dbms_session.set_identifier(c_a);
  verify(logger.get_pref('LEVEL') = 'APEX' and logger.ok_to_log(logger.g_apex), 'legacy APEX threshold');
  dbms_session.clear_identifier;
  logger.unset_client_level(c_a);
  delete from logger_prefs where pref_type='LOGGER' and pref_name='PREF_BY_CLIENT_ID_EXPIRE_HOURS';
  l_restore_expiry := true;
  commit;
  begin
    logger.set_level('DEBUG', c_a);
    raise_application_error(-20151,'missing expiry accepted');
  exception when others then
    if sqlcode <> -20000 or instr(sqlerrm,'PREF_BY_CLIENT_ID_EXPIRE_HOURS') = 0 then raise; end if;
  end;
  for i in 1 .. 2 loop
    -- First INSERT, then UPDATE the same override.
    logger.set_level('DEBUG', c_a, 'TRUE', 0);
    select count(*) into l_count from logger_prefs_by_client_id
     where client_id = c_a and created_date = expiry_date and expiry_date <= sysdate;
    verify(l_count = 1, 'zero lifetime must expire at creation, pass ' || i);
  end loop;
  logger.unset_client_level(c_a);
  restore_expiry;
  begin
    logger.set_level('DEBUG', c_a, 'TRUE', -0.5);
    raise_application_error(-20151,'negative expiry accepted');
  exception when others then
    if sqlcode <> -20000 or instr(sqlerrm,'p_client_id_expire_hours') = 0 then raise; end if;
  end;
  logger.set_pref('LOGGER','INCLUDE_CALL_STACK','TRUE');
  commit;
  logger.set_level('DEBUG');
  savepoint before_stack;
  logger.set_pref('LOGGER','INCLUDE_CALL_STACK','FALSE');
  check_stack(0);
  rollback to before_stack;
  check_stack(1);

  -- Another transaction reads TRUE before the pending FALSE is committed.
  logger.set_pref('LOGGER','INCLUDE_CALL_STACK','FALSE');
  check_committed_stack;
  commit;
  check_stack(0);
  logger.set_pref('LOGGER','INCLUDE_CALL_STACK','TRUE');
  commit;
  logger.set_level('ERROR');
  dbms_session.set_identifier(c_a);
  logger.set_level('DEBUG', c_a);
  verify(logger.get_pref('LEVEL') = 'DEBUG', 'client level overrides global ERROR');
  verify(logger.get_pref('INCLUDE_CALL_STACK') = 'TRUE', 'own insert default');
  logger.set_level('DEBUG', c_a, 'FALSE');
  logger.set_level('DEBUG', c_b);
  dbms_session.set_identifier(c_b);
  verify(logger.get_pref('INCLUDE_CALL_STACK') = 'TRUE', 'foreign insert default');
  logger.set_level('DEBUG', c_b, 'FALSE');
  verify(logger.get_pref('INCLUDE_CALL_STACK') = 'FALSE', 'explicit value');
  dbms_session.set_identifier(c_a);
  logger.set_level('DEBUG', c_b);
  logger.set_level('DEBUG', c_a);
  verify(logger.get_pref('INCLUDE_CALL_STACK') = 'TRUE', 'own update default');
  dbms_session.set_identifier(c_b);
  verify(logger.get_pref('INCLUDE_CALL_STACK') = 'TRUE', 'foreign update default');
  logger.set_level('ERROR', c_b, 'FALSE');
  verify(not logger.ok_to_log(logger.g_debug), 'lower override immediately');
  logger.set_level('WARNING');
  logger.set_level('DEBUG', c_b, 'FALSE', 3/3600);
  verify(logger.ok_to_log(logger.g_debug) and logger.get_pref('INCLUDE_CALL_STACK') = 'FALSE',
         'active override');
  check_stack(0);
  dbms_session.sleep(3.2);
  verify(not logger.ok_to_log(logger.g_debug) and logger.get_pref('INCLUDE_CALL_STACK') = 'TRUE',
         'expired override after cache hit');
  check_stack(1);
  select count(*) into l_count from logger_prefs_by_client_id where client_id = c_b;
  verify(l_count = 1, 'expiry must work before cleanup');
  logger.unset_client_level;
  select count(*) into l_count from logger_prefs_by_client_id where client_id = c_b;
  verify(l_count = 0, 'expired row cleaned');
  dbms_session.set_identifier(c_a);
  verify(logger.ok_to_log(logger.g_debug), 'active override survives cleanup');

  reject_write('g_log_id := 123');
  reject_write('last_log_id := 123');
  reject_write('g_scope_allow(''next'') := false');
  reject_write('g_scope_deny(''next'') := false');

  -- A legacy caller can still write this variable. Only explicit use
  -- should pass its contents to Logger, even within the same request.
  logger.append_param(logger.gc_empty_tab_param, 'legacy', 'legacy-marker');
  logger.log('explicit', p_params => logger.gc_empty_tab_param);
  l_id := logger.last_log_id;
  select count(*) into l_count from logger_logs
   where id = l_id and instr(extra, 'legacy-marker') > 0;
  verify(l_count = 1, 'explicit legacy parameters');
  l_id := logger.log('omitted');
  select count(*) into l_count from logger_logs where id = l_id and extra is null;
  verify(l_count = 1, 'omitted parameters must start empty');
  logger.log_error('omitted error', p_extra => 'caller payload');
  l_id := logger.last_log_id;
  select count(*) into l_count from logger_logs
   where id = l_id and dbms_lob.compare(extra, to_clob('caller payload')) = 0;
  verify(l_count = 1, 'omitted error parameters must leave EXTRA intact');

  savepoint request_start;
  begin
    logger.set_ref_id('previous');
    logger.time_start('previous', false);
    logger.deny_scope('next');
    logger.allow_scope('previous');
    logger.set_plugin_strict(true);
    verify(not logger.ok_to_log(logger.g_timing, 'next'), 'timing and scope filtered');
    logger.ins_logger_logs(p_logger_level => logger.g_timing, p_scope => 'next',
      po_id => l_id, p_ref_id => 'direct');
    select count(*) into l_count from logger_logs
      where id = l_id and scope = 'next' and ref_id = 'direct';
    verify(l_count = 1, 'direct insert bypasses both filters and accepts a reference');
    logger.ins_logger_logs(p_logger_level => -1, po_id => l_id);
    verify(l_id is null and logger.last_log_id is null and logger.last_log_status = 'INSERT_FAILED'
      and logger.last_log_error_code is not null, 'failed direct insert diagnostics');
    verify(logger.log_failure_count > 0, 'failure seeded');
    logger.log('previous', 'previous');
    verify(logger.last_log_id is not null, 'previous ID seeded');
    raise_application_error(-20152, 'aborted request');
  exception when others then
    if sqlcode <> -20152 then raise; end if;
    logger.reset_session;
  end;
  rollback to request_start;
  verify(logger.gc_empty_tab_param.count = 0, 'legacy parameter reset');
  verify(logger.last_log_id is null and logger.last_log_status is null and
         logger.last_log_error_code is null and logger.log_failure_count = 0, 'diagnostics');
  verify(sys_context('USERENV','CLIENT_IDENTIFIER') = c_a and logger.ok_to_log(logger.g_debug),
         'pool identity and override retained');
  verify(logger.time_stop_seconds('previous', p_log_in_table => false) is null, 'old timer');
  logger.append_sensitive_param(l_params, 'credential');
  l_id := logger.log('next', 'next', p_params => l_params);
  select count(*) into l_count from logger_logs where id = l_id and ref_id is null
    and instr(extra,'[REDACTED]') > 0;
  verify(l_count = 1, 'filters, reference and sensitive parameter');

  l_names(1) := 'HTTP_COOKIE'; l_values(1) := 'private-cookie';
  l_names(2) := 'Http-Authorization'; l_values(2) := 'private-auth';
  l_names(3) := 'HTTP_HOST'; l_values(3) := 'public-host';
  l_names(4) := 'HTTP_X_API_KEY'; l_values(4) := 'private-key';
  l_names(5) := 'HTTP_X_AUTH_TOKEN'; l_values(5) := 'private-token';
  owa.init_cgi_env(5, l_names, l_values);
  logger.log_cgi_env;
  l_id := logger.last_log_id;
  select count(*) into l_count from logger_logs where id = l_id
    and instr(extra,'public-host') > 0 and instr(extra,'private-') = 0;
  verify(l_count = 1, 'CGI credentials');
  l_names(5) := 'EMPTY_VARIABLE'; l_values(5) := null;
  owa.init_cgi_env(5, l_names, l_values);
  verify(instr(logger.get_cgi_env, 'EMPTY_VARIABLE') = 0
    and instr(logger.get_cgi_env(p_show_null => true), 'EMPTY_VARIABLE') > 0, 'CGI variables without a value');
  cleanup;
  dbms_output.put_line('Session checks passed');
exception when others then
@@cleanup_on_failure.sql
end;
/

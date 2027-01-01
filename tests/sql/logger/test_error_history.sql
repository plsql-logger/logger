-- Automatic history of suppressed calls, written as rows with the next error.
-- Requires an installed Logger and its owner.
set serveroutput on
whenever sqlerror exit failure rollback
declare
  l_level logger_prefs.pref_value%type := logger.get_pref('LEVEL');
  l_id number;
  l_other number;
  n number;

  procedure verify(p_ok in boolean, p_name in varchar2) is
  begin
    if p_ok is null or not p_ok then
      raise_application_error(-20100, 'Failed: ' || p_name);
    end if;
    dbms_output.put_line('PASS: ' || p_name);
  end verify;

  -- Rows written for one error, in the order of the calls.
  function history(p_id in number) return varchar2 is
    l_result varchar2(32767);
  begin
    for r in (select text from logger_logs
               where extra like 'History of log entry ' || p_id || chr(10) || '%'
               order by time_stamp, id) loop
      l_result := l_result || r.text || ';';
    end loop;
    return l_result;
  end history;

  procedure set_history(p_value in varchar2) is
  begin
    logger.set_pref('LOGGER', 'ERROR_HISTORY', p_value);
    commit;
  end set_history;

  procedure rejected(p_value in varchar2) is
  begin
    begin
      logger.set_pref('LOGGER', 'ERROR_HISTORY', p_value);
    exception when others then
      rollback;
      return;
    end;
    rollback;
    raise_application_error(-20100, 'Accepted ERROR_HISTORY ' || p_value);
  end rejected;
begin
  logger.reset_session;
  dbms_session.clear_identifier;
  logger.set_level('ERROR');

  -- Off by default.
  logger.log('before', 'hist.off');
  l_id := logger.log_error('error', 'hist.off');
  verify(l_id is not null and history(l_id) is null, 'no history without the preference');

  for v in (select column_value x from table(sys.odcivarchar2list('-1', '1001', '1.5', 'x'))) loop
    rejected(v.x);
  end loop;
  verify(true, 'invalid sizes are rejected');

  set_history('3');
  logger.log('one', 'hist.a');
  logger.log_info('two', 'hist.b', p_ref_id => 'R1');
  logger.log_warning('three', 'hist.a', p_params => logger.tab_param());
  logger.log('four', 'HIST.A');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) = 'two;three;four;', 'last suppressed calls in order');
  verify(logger.last_log_id = l_id and logger.last_log_status = 'STORED', 'error keeps its ID and status');
  select count(*) into n from logger_logs h join logger_logs e on e.id = l_id
   where h.extra like 'History of log entry ' || l_id || chr(10) || '%' and h.time_stamp <= e.time_stamp
     and h.logger_level in (logger.g_debug, logger.g_information, logger.g_warning)
     and h.scope in ('hist.a', 'hist.b') and h.sid = e.sid;
  verify(n = 3, 'rows keep level, scope and original time');
  select count(*) into n from logger_logs where text = 'two' and ref_id = 'R1' and scope = 'hist.b';
  verify(n = 1, 'rows keep the reference ID');
  l_other := logger.log_error('again', 'hist.a');
  verify(history(l_other) is null, 'history is written once');

  -- Parameters
  declare
    l_params logger.tab_param;
  begin
    logger.append_param(l_params, 'p_id', 42);
    logger.log('params', 'hist.a', null, l_params);
    l_id := logger.log_error('error', 'hist.a');
    select count(*) into n from logger_logs
     where text = 'params' and extra like 'History of log entry ' || l_id || '%p_id: 42%';
    verify(n = 1, 'rows keep parameters');
  end;

  -- Stored calls already have a row.
  logger.set_scope_level('hist.stored', 'DEBUG', 1);
  logger.log('stored', 'hist.stored.x');
  logger.log('hidden', 'hist.a');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) = 'hidden;', 'stored calls are not written twice');
  logger.unset_scope_level('hist.stored');

  -- Filters and OFF
  logger.deny_scope('hist.deny%');
  logger.set_scope_level('hist.quiet', 'OFF', 1);
  logger.log('denied', 'hist.deny.x');
  logger.log('off', 'hist.quiet');
  logger.log('kept', 'hist.a');
  logger.log_error('denied error', 'hist.deny.x');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) = 'kept;', 'filters and OFF are respected');
  logger.unset_scope_level('hist.quiet');
  logger.clear_scope_filters;

  -- The application owns the history while its own buffer is active.
  logger.log('automatic', 'hist.a');
  logger.begin_buffer;
  logger.log('manual', 'hist.a');
  verify(logger.buffer_snapshot like '%manual%' and logger.buffer_snapshot not like '%automatic%',
    'explicit buffer starts empty');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) is null, 'explicit buffer pauses automatic rows');
  logger.end_buffer;
  logger.log('resumed', 'hist.a');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) = 'resumed;', 'automatic history resumes');
  verify(logger.buffer_snapshot is null, 'no snapshot without an explicit buffer');

  -- Request boundaries
  logger.log('old request', 'hist.a');
  logger.reset_session;
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) is null, 'reset_session discards the history');
  dbms_session.set_identifier('HIST_A');
  logger.log('client a', 'hist.a');
  dbms_session.set_identifier('HIST_B');
  logger.log('client b', 'hist.a');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) = 'client b;', 'another client identifier starts a new history');
  logger.log('client b again', 'hist.a');
  dbms_session.clear_identifier;
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) is null, 'an error of another client gets no foreign history');

  -- The caller's transaction stays independent.
  delete from logger_logs where scope = 'hist.b';
  logger.log('tx', 'hist.a');
  l_id := logger.log_error('error', 'hist.a');
  rollback;
  select count(*) into n from logger_logs where scope = 'hist.b';
  verify(history(l_id) = 'tx;' and n > 0, 'history leaves the transaction of the caller alone');

  -- Like LEVEL, the setting commits on its own and never blocks SET_LEVEL.
  logger.set_pref('LOGGER', 'ERROR_HISTORY', '4');
  logger.set_level('ERROR');
  rollback;
  verify(logger.get_pref('ERROR_HISTORY') = '4', 'setting survives a rollback');
  -- SET_LEVEL restores a deleted LEVEL row with the size.
  delete from logger_prefs where pref_type = 'LOGGER' and pref_name = 'LEVEL';
  commit;
  logger.set_level('ERROR');
  logger.log('repaired', 'hist.a');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) = 'repaired;', 'a repaired LEVEL row keeps the history');

  -- Switching off takes effect with the next call.
  logger.log('stale', 'hist.a');
  set_history('0');
  logger.log('ignored', 'hist.a');
  set_history('3');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) is null, 'switching off discards the history');
  logger.log('last', 'hist.a');
  set_history('0');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) is null, 'no rows after switching off');

  -- An active client override ends a running history.
  for l_off in 0 .. 1 loop
    set_history('3');
    dbms_session.set_identifier('HIST_A');
    logger.log('before override', 'hist.a');
    logger.set_level('ERROR', 'HIST_A');
    commit;
    if l_off = 1 then
      set_history('0');
    end if;
    l_id := logger.log_error('error', 'hist.a');
    verify(history(l_id) is null, 'override discards the history, switched off=' || l_off);
    logger.unset_client_level('HIST_A');
    commit;
    set_history('3');
    logger.log('before override', 'hist.a');
    logger.set_level('ERROR', 'HIST_A');
    commit;
    logger.log('during override', 'hist.a');
    logger.unset_client_level('HIST_A');
    commit;
    logger.log('after override', 'hist.a');
    l_id := logger.log_error('error', 'hist.a');
    verify(history(l_id) = 'after override;', 'history restarts after an override, switched off=' || l_off);
    dbms_session.clear_identifier;
  end loop;

  -- A new size applies to the running history and keeps the newest calls.
  for r in (select 1 new_size, 'c;' direct, 'd;' next_call from dual
            union all select 5, 'a;b;c;', 'a;b;c;d;' from dual) loop
    for l_calls in 0 .. 1 loop
      set_history('3');
      logger.log('a', 'hist.a');
      logger.log('b', 'hist.a');
      logger.log('c', 'hist.a');
      set_history(r.new_size);
      if l_calls = 1 then
        logger.log('d', 'hist.a');
      end if;
      l_id := logger.log_error('error', 'hist.a');
      verify(nvl(history(l_id), '-') = case l_calls when 0 then r.direct else r.next_call end,
        'size 3 to ' || r.new_size || ', further calls=' || l_calls);
    end loop;
  end loop;

  -- Long entries count like short ones, also after refilling.
  for r in (select column_value size_ from table(sys.odcinumberlist(100, 1000))) loop
    set_history(r.size_);
    for l_round in 1 .. 2 loop
      for i in 0 .. r.size_ loop
        logger.log(rpad(i || '.', 1024, 'x'), 'hist.long', p_params => logger.tab_param());
      end loop;
      l_id := logger.log_error('error', 'hist.a');
      select count(*) into n from logger_logs
       where scope = 'hist.long' and lengthb(text) = 1024 and text not like '0.%'
         and extra like 'History of log entry ' || l_id || chr(10) || '%';
      verify(n = r.size_, 'keeps ' || r.size_ || ' long entries, round ' || l_round);
    end loop;
  end loop;

  -- Stored calls in between also show a new client or setting.
  set_history('3');
  logger.set_scope_level('hist.stored', 'DEBUG', 1);
  dbms_session.set_identifier('HIST_A');
  logger.log('first request', 'hist.a');
  dbms_session.set_identifier('HIST_B');
  logger.log('stored', 'hist.stored');
  dbms_session.set_identifier('HIST_A');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) is null, 'a stored call of another client ends the history');
  dbms_session.clear_identifier;
  logger.log('before off', 'hist.a');
  set_history('0');
  logger.log('stored', 'hist.stored');
  set_history('3');
  l_id := logger.log_error('error', 'hist.a');
  verify(history(l_id) is null, 'a stored call ends a history that was switched off');
  logger.unset_scope_level('hist.stored');

  -- The copy on the LEVEL row follows the preference only.
  begin
    execute immediate q'~update logger_prefs set history_size = 7
      where pref_type = 'LOGGER' and pref_name = 'LEVEL'~';
    rollback;
    verify(false, 'direct update of the size is rejected');
  exception when others then
    rollback;
    verify(instr(sqlerrm, 'Use logger.set_pref') > 0, 'direct update of the size is rejected');
  end;

  set_history('0');
  logger.reset_session;
  logger.set_level(l_level);
  delete from logger_logs where scope like 'hist.%' or extra like 'History of log entry %';
  commit;
  dbms_output.put_line('Error history checks passed');
end;
/
-- A failed write of the history never costs the error.
declare
  l_level logger_prefs.pref_value%type := logger.get_pref('LEVEL');
  l_id number;
  n number;
begin
  logger.set_level('ERROR');
  logger.set_pref('LOGGER', 'ERROR_HISTORY', '5');
  commit;
  execute immediate q'~create or replace trigger logger_test_history before insert on logger_logs for each row
    when (new.text = 'refused') begin raise_application_error(-20123, 'refused'); end;~';
  logger.log('first', 'hist.fail');
  logger.log('refused', 'hist.fail');
  l_id := logger.log_error('error', 'hist.fail');
  execute immediate 'drop trigger logger_test_history';
  select count(*) into n from logger_logs where scope = 'hist.fail';
  if not nvl(n = 1 and logger.last_log_status = 'STORED' and logger.last_log_id = l_id
     and logger.log_failure_count = 1, false) then
    raise_application_error(-20100, 'Failed history write: id=' || l_id || ' rows=' || n
      || ' status=' || logger.last_log_status || ' failures=' || logger.log_failure_count);
  end if;
  logger.log('next', 'hist.fail');
  l_id := logger.log_error('error', 'hist.fail');
  select count(*) into n from logger_logs where extra like 'History of log entry ' || l_id || chr(10) || '%';
  if n <> 1 then raise_application_error(-20100, 'History did not recover'); end if;
  logger.set_pref('LOGGER', 'ERROR_HISTORY', '0');
  logger.set_level(l_level);
  logger.reset_session;
  delete from logger_logs where scope = 'hist.fail';
  commit;
  dbms_output.put_line('Error history failure checks passed');
end;
/
-- A trigger that logs must not change the history that is being written.
exec logger.set_pref('LOGGER', 'ERROR_HISTORY', '5')
create or replace trigger logger_test_history after insert on logger_logs for each row
  when (new.scope = 'hist.loop')
begin
  logger.log(:new.text || 'a', 'hist.trigger');
  logger.log(:new.text || 'b', 'hist.trigger');
  if :new.text = '3' then logger.log_error('nested', 'hist.nested'); end if;
end;
/
declare
  l_level logger_prefs.pref_value%type := logger.get_pref('LEVEL');
  l_id number;
  l_texts varchar2(4000);
  n number;
  procedure check_texts(p_expected varchar2, p_name varchar2) is
  begin
    select listagg(text || '@' || scope, ' ') within group (order by id) into l_texts
      from logger_logs where extra like 'History of log entry ' || l_id || chr(10) || '%';
    if not nvl(nvl(l_texts, '-') = p_expected and logger.last_log_id = l_id
       and logger.last_log_status = 'STORED' and logger.log_failure_count = 0, false) then
      raise_application_error(-20100, p_name || ': ' || l_texts || ' id=' || l_id || ' status=' ||
        logger.last_log_status || ' failures=' || logger.log_failure_count);
    end if;
  end;
begin
  logger.reset_session;
  logger.set_level('ERROR');
  for i in 1 .. 5 loop logger.log(i, 'hist.loop'); end loop;
  l_id := logger.log_error('error', 'hist.a');
  check_texts('1@hist.loop 2@hist.loop 3@hist.loop 4@hist.loop 5@hist.loop', 'logging trigger');
  select count(*) into n from logger_logs where scope = 'hist.nested';
  if n <> 1 then raise_application_error(-20100, 'Nested error: ' || n); end if;
  l_id := logger.log_error('error', 'hist.a');
  check_texts('-', 'nothing left from the trigger');
  logger.log('next', 'hist.b');
  l_id := logger.log_error('error', 'hist.a');
  check_texts('next@hist.b', 'capture continues');
  logger.reset_session;
  logger.set_level(l_level);
  delete from logger_logs where scope like 'hist.%';
  commit;
  dbms_output.put_line('Error history trigger checks passed');
end;
/
-- The plugin receives each error once, also if the trigger logs one in between.
create table logger_test_plugin_calls(call_no number generated always as identity, log_id number, text varchar2(100));
create or replace procedure logger_test_plugin(p_rec in logger.rec_logger_log) is
begin
  insert into logger_test_plugin_calls(log_id, text) values (p_rec.id, substr(p_rec.text, 1, 100));
end;
/
variable old_plugin varchar2(255)
begin
  :old_plugin := logger.get_pref('PLUGIN_FN_ERROR');
  logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'LOGGER_TEST_PLUGIN');
  commit;
end;
/
exec logger_configure
declare
  l_level logger_prefs.pref_value%type := logger.get_pref('LEVEL');
  l_id number;
  l_nested number;
  l_calls varchar2(4000);
begin
  logger.reset_session;
  logger.set_level('ERROR');
  for i in 1 .. 5 loop logger.log(i, 'hist.loop'); end loop;
  l_id := logger.log_error('outer', 'hist.a');
  select max(id) into l_nested from logger_logs where scope = 'hist.nested';
  select listagg(log_id || ':' || text, ' ') within group (order by call_no) into l_calls from logger_test_plugin_calls;
  -- NULL counts as a failure.
  if not nvl(l_id is not null and l_nested is not null and l_calls = l_nested || ':nested ' || l_id || ':outer'
     and logger.last_log_id = l_id and logger.last_log_status = 'STORED'
     and logger.get_plugin_rec(logger.g_error).id = l_id, false) then
    raise_application_error(-20100, 'Plugin calls: ' || l_calls || ' outer=' || l_id || ' nested=' || l_nested ||
      ' last=' || logger.last_log_id || ' status=' || logger.last_log_status);
  end if;
  logger.reset_session;
  logger.set_level(l_level);
  delete from logger_logs where scope like 'hist.%';
  commit;
  dbms_output.put_line('Error history plugin checks passed');
end;
/
exec logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', :old_plugin)
commit;
exec logger_configure
drop trigger logger_test_history;
drop procedure logger_test_plugin;
drop table logger_test_plugin_calls purge;
-- A direct DELETE of the preference leaves the copy. VALIDATE_LOGGER repairs it.
exec logger.set_pref('LOGGER', 'ERROR_HISTORY', '5')
delete from logger_prefs where pref_type = 'LOGGER' and pref_name = 'ERROR_HISTORY';
commit;
exec validate_logger
declare
  n number;
begin
  select history_size into n from logger_prefs where pref_type = 'LOGGER' and pref_name = 'LEVEL';
  if n <> 0 then raise_application_error(-20100, 'VALIDATE_LOGGER left the size at ' || n); end if;
  dbms_output.put_line('Error history validation passed');
end;
/

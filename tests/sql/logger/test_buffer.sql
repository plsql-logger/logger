-- Dedicated test owner only. Session-local history of recent log calls.
set serveroutput on size unlimited
declare
  l_level logger_prefs.pref_value%type;
  l_text clob;
  l_again clob;
  l_params logger.tab_param;
  l_empty logger.tab_param;
  l_count number;
  l_id number;
  l_extra clob;
  l_calendar varchar2(64);
  procedure verify(p_ok boolean, p_label varchar2) is
  begin
    if not nvl(p_ok, false) then
      raise_application_error(-20161, p_label || ': ' || dbms_lob.substr(l_text, 1500));
    end if;
  end;
  function has(p_value varchar2) return boolean is
  begin
    return dbms_lob.instr(l_text, p_value) > 0;
  end;
  procedure rejects(p_detail varchar2, p_entries number) is
  begin
    logger.begin_buffer(p_detail, p_entries);
    raise_application_error(-20161, 'accepted ' || p_detail || '/' || p_entries);
  exception when others then
    if sqlcode <> -20000 then raise; end if;
  end;
  procedure cleanup is
  begin
    logger.reset_session;
    dbms_session.clear_identifier;
    if l_calendar is not null then dbms_session.set_nls('nls_calendar', '''' || l_calendar || ''''); end if;
    if l_level is not null then logger.set_level(l_level); end if;
  end;
begin
  select pref_value into l_level from logger_prefs where pref_type = 'LOGGER' and pref_name = 'LEVEL';
  logger.reset_session;
  logger.set_level('ERROR');

  verify(logger.buffer_snapshot is null, 'no buffer');
  logger.end_buffer;
  logger.log('before start');
  logger.begin_buffer;
  verify(logger.buffer_snapshot is null, 'empty buffer');

  -- Stored and suppressed calls appear once each. Aliases do not add a second.
  logger.log('step debug', 'Buffer.One');
  verify(logger.last_log_id is null and logger.last_log_status = 'SKIPPED', 'suppressed call');
  logger.log_info('step info');
  l_id := logger.log_warn('step warning');
  verify(l_id is null, 'suppressed function');
  l_id := logger.log_error('step error');
  verify(l_id is not null and logger.last_log_status = 'STORED', 'stored call');
  logger.log_permanent('step permanent');
  logger.log(null, p_extra => 'only extra');
  l_id := logger.last_log_id;
  l_text := logger.buffer_snapshot;
  verify(logger.last_log_status = 'SKIPPED' and logger.last_log_id is null, 'snapshot keeps status');
  verify(has('Entries: 4 | Evicted: 0 | Truncated: 0 | Dropped: 0'), 'entry count');
  verify(has('DEBUG       buffer.one' || chr(10) || '  step debug'), 'debug entry');
  verify(has('INFORMATION -' || chr(10) || '  step info') and has('step warning') and has('step error'), 'levels');
  verify(not has('before start') and not has('permanent') and not has('only extra'), 'excluded calls');
  verify(regexp_like(l_text, '#1 [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}\.[0-9]{6}Z DEBUG'), 'timestamp');
  l_again := logger.buffer_snapshot;
  verify(dbms_lob.compare(l_text, l_again) = 0, 'snapshot does not clear');

  -- The filters and an effective OFF exclude a call. OK_TO_LOG captures nothing.
  logger.begin_buffer;
  logger.deny_scope('secret.%');
  logger.log('denied', 'secret.key');
  logger.clear_scope_filters;
  logger.allow_scope('open.%');
  logger.log('not allowed', 'closed.x');
  logger.log('allowed', 'open.x');
  logger.log('no scope');
  logger.clear_scope_filters;
  if logger.ok_to_log('DEBUG') then null; end if;
  logger.set_level('OFF');
  logger.log_error('while off');
  logger.set_level('PERMANENT');
  logger.log_error('while permanent');
  verify(logger.last_log_status = 'SKIPPED', 'permanent suppresses error');
  -- An active client level decides, as for storing.
  dbms_session.set_identifier('TEST_BUFFER');
  logger.set_level('OFF', 'TEST_BUFFER');
  logger.log('client off');
  logger.set_level('DEBUG', 'TEST_BUFFER');
  logger.log('client debug');
  verify(logger.last_log_status = 'STORED', 'client override stores');
  logger.unset_client_level('TEST_BUFFER');
  dbms_session.clear_identifier;
  logger.set_level('ERROR');
  l_text := logger.buffer_snapshot;
  verify(has('Entries: 4 ') and has('  allowed') and has('no scope') and has('while permanent')
    and has('client debug'), 'eligible calls');
  verify(not has('denied') and not has('not allowed') and not has('while off') and not has('client off'),
    'ineligible calls');

  -- TEXT ignores parameters. PARAMS keeps a bounded copy of the values.
  logger.append_param(l_params, 'order_id', 4711);
  logger.begin_buffer;
  logger.log('text detail', p_params => l_params);
  logger.log(null, p_params => l_params);
  l_text := logger.buffer_snapshot;
  verify(has('Entries: 1 ') and not has('4711'), 'TEXT detail');
  logger.begin_buffer(' params ');
  logger.set_ref_id('REF-1');
  logger.log('params detail', p_params => l_params);
  l_params(1).val := 'changed';
  logger.log(null, p_params => l_params, p_ref_id => 'REF-2');
  l_params.delete;
  l_params(-5).name := 'sparse'; l_params(-5).val := 'a';
  l_params(7).name := 'null value';
  l_params(9).name := 'x'; l_params(9).val := 'b' || chr(10) || '#9 fake';
  l_params(10).name := 'four'; l_params(11).name := 'five';
  logger.log('many', p_params => l_params);
  l_params := l_empty;
  l_params(1).name := 'long'; l_params(1).val := rpad(unistr('\20AC'), 32767/4, unistr('\20AC'));
  logger.log('long value', p_params => l_params);
  l_text := logger.buffer_snapshot;
  verify(has('order_id: 4711') and has('order_id: changed') and has('ref_id=REF-1') and has('ref_id=REF-2'),
    'copied values and references');
  verify(has('sparse: a' || chr(10) || '  null value: ' || chr(10) || '  x: b' || chr(10) || '  #9 fake')
    and has('four: ') and not has('five'), 'sparse and limited list');
  verify(has('Entries: 4 | Evicted: 0 | Truncated: 2 ') and has('[truncated]'), 'truncated parameters');
  logger.set_ref_id(null);

  -- Entry limit and oversized values.
  logger.begin_buffer(p_max_entries => 3);
  for i in 1 .. 10 loop logger.log('entry ' || i || '.'); end loop;
  l_text := logger.buffer_snapshot;
  verify(has('Entries: 3 | Evicted: 7 ') and has('#8 ') and has('entry 10.') and not has('entry 7.'), 'eviction');
  -- Only the number of entries counts, whatever their length.
  for r in (select column_value n from table(sys.odcinumberlist(100, 1000))) loop
    for l_full in 0 .. 1 loop
      l_params := l_empty;
      if l_full = 1 then
        logger.append_param(l_params, 'p', rpad('p', 2000, 'p'));
      end if;
      logger.begin_buffer('PARAMS', r.n);
      for i in 1 .. r.n loop
        logger.log(rpad(i || '.', 1024, 'x'), case l_full when 1 then rpad('s', 1000, 's') end, null, l_params,
          case l_full when 1 then rpad('r', 255, 'r') end);
      end loop;
      l_text := logger.buffer_snapshot;
      verify(has('Entries: ' || r.n || ' | Evicted: 0 ') and has('  1.x') and has('  ' || r.n || '.x'), 'keeps ' || r.n);
      verify(dbms_lob.getlength(l_text) > r.n * case l_full when 1 then 2791 else 1024 end, 'complete output ' || r.n);
      logger.log('one more');
      l_text := logger.buffer_snapshot;
      verify(has('Entries: ' || r.n || ' | Evicted: 1 ') and not has('  1.x') and has('  2.x') and has('one more'),
        'evicts only the oldest of ' || r.n);
    end loop;
  end loop;
  l_params := l_empty;
  logger.begin_buffer(p_max_entries => 100);
  for i in 1 .. 250 loop
    logger.log(i || '.' || rpad(unistr('\20AC'), mod(i * 7919, 400) + 1, unistr('\20AC')));
  end loop;
  l_text := logger.buffer_snapshot;
  verify(has('Entries: 100 | Evicted: 150 ') and not has('  150.') and has('  151.') and has('  250.'),
    'mixed lengths and multibyte text');
  logger.log('bad scope', rpad('s', 1001, 's'));
  logger.log('bad reference', p_ref_id => rpad('r', 256, 'r'));
  l_text := logger.buffer_snapshot;
  verify(has('Dropped: 2') and not has('bad '), 'oversized metadata');

  -- Independent of a session calendar and unaffected by the caller transaction.
  select value into l_calendar from nls_session_parameters where parameter = 'NLS_CALENDAR';
  dbms_session.set_nls('nls_calendar', '''THAI BUDDHA''');
  logger.begin_buffer;
  savepoint before_buffer;
  logger.log('calendar');
  rollback to before_buffer;
  l_text := logger.buffer_snapshot;
  dbms_session.set_nls('nls_calendar', '''' || l_calendar || '''');
  verify(has('#1 ' || to_char(sys_extract_utc(systimestamp), 'yyyy')) and has('calendar'), 'gregorian year');

  -- A rejected start keeps the running buffer.
  rejects('FULL', 10); rejects(null, 10); rejects('TEXT', 0); rejects('TEXT', 1001); rejects('TEXT', null);
  l_text := logger.buffer_snapshot;
  verify(has('calendar'), 'rejected start');

  -- Attach the history to one error. The current error is not in its own history.
  logger.begin_buffer;
  begin
    raise_application_error(-20162, 'inner timeout');
  exception when others then
    logger.log_error;
    verify(sqlcode = -20162, 'keeps SQLCODE');
  end;
  l_id := logger.log_error('outer', p_extra => logger.buffer_snapshot);
  select extra into l_extra from logger_logs where id = l_id;
  l_text := l_extra;
  verify(has('inner timeout') and not has('outer'), 'attached history');
  l_text := logger.buffer_snapshot;
  verify(has('outer') and has('Entries: 2 '), 'error entries');

  -- Every way to stop leaves nothing for the next request.
  logger.end_buffer; logger.end_buffer;
  verify(logger.buffer_snapshot is null, 'end');
  logger.begin_buffer; logger.log('request A'); logger.begin_buffer;
  verify(logger.buffer_snapshot is null, 'restart');
  logger.log('request A'); logger.reset_session;
  verify(logger.buffer_snapshot is null, 'reset');
  logger.log('after reset');
  verify(logger.buffer_snapshot is null, 'inactive after reset');

  -- The package itself is not a second API.
  begin
    execute immediate 'begin logger_buffer.stop_capture; end;';
    raise_application_error(-20161, 'LOGGER_BUFFER is callable');
  exception when others then
    if sqlcode <> -6550 or instr(sqlerrm, 'PLS-00904') = 0 then raise; end if;
  end;
  cleanup;
  dbms_output.put_line('Buffer checks passed');
exception when others then
@@cleanup_on_failure.sql
end;
/

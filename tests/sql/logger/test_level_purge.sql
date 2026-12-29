-- Disposable owner only. PURGE operates on all eligible rows in the schema.
set serveroutput on
declare
  l_scope constant varchar2(80) := 'purge_' || rawtohex(sys_guid());
  l_today constant date := trunc(cast(sys_extract_utc(systimestamp) as date));
  l_checks pls_integer := 0;
  l_null number;
  l_null_name varchar2(30);
  l_min varchar2(255) := logger.get_pref('PURGE_MIN_LEVEL');
  l_days varchar2(255) := logger.get_pref('PURGE_AFTER_DAYS');
  l_debug_days varchar2(255) := logger.get_pref('PURGE_AFTER_DAYS_DEBUG');
  l_error_days varchar2(255) := logger.get_pref('PURGE_AFTER_DAYS_ERROR');
  l_level varchar2(255) := logger.get_pref('LEVEL');

  procedure verify(p_ok boolean, p_message varchar2) is
  begin
    if not p_ok or p_ok is null then
      raise_application_error(-20101, p_message);
    end if;
    l_checks := l_checks + 1;
  end;

  procedure seed(p_level number, p_age number) is
  begin
    insert into logger_logs(id, logger_level, time_stamp, scope)
    values (logger_logs_seq.nextval, p_level, l_today - p_age, l_scope);
  end;

  function remaining(p_level number default null) return number is
    n number;
  begin
    select count(*) into n from logger_logs
     where scope = l_scope and (p_level is null or logger_level = p_level);
    return n;
  end;

  procedure reject(p_case varchar2) is
  begin
    case p_case
      when 'typo' then logger.purge('1', 'DEUBG');
      when 'blank' then logger.purge('1', '   ');
      when 'sentinel' then logger.purge(1, -1);
      when 'gap' then logger.purge(1, 3);
      when 'fraction' then logger.purge(1, 1.5);
      when 'null number' then logger.purge(1, l_null);
      when 'bad days' then logger.purge(-1, logger.g_error);
      when 'zero' then logger.purge('0', 'ERROR');
      when 'decimal' then logger.purge(1.5, logger.g_error);
      when 'malformed' then logger.purge('1,5', 'ERROR');
      when 'preference' then logger.set_pref('LOGGER', 'PURGE_MIN_LEVEL', 'deubg');
      when 'numeric threshold' then logger.set_pref('LOGGER', 'LEVEL', '16');
      when 'numeric purge' then logger.set_pref('LOGGER', 'PURGE_MIN_LEVEL', '16');
      when 'invalid numeric level' then logger.set_level('3');
      when 'blank preference' then logger.set_pref('LOGGER', 'LEVEL', ' ');
      when 'level' then logger.set_level('D EBUG');
      when 'missing' then logger.purge;
      when 'stored' then logger.purge;
      when 'late error' then logger.purge(1, logger.g_error);
    end case;
    raise_application_error(-20102, 'Accepted ' || p_case);
  exception
    when others then
      if sqlcode <> -20000 then raise; end if;
      verify(remaining() = 4, 'Partial purge for ' || p_case);
  end;

  -- Simulate malformed values inherited from an earlier installation.
  procedure legacy_pref(p_name varchar2, p_value varchar2) is
  begin
    execute immediate 'alter trigger biu_logger_prefs disable';
    begin
      update logger_prefs set pref_value = p_value where pref_type = 'LOGGER' and pref_name = p_name;
      verify(sql%rowcount = 1, 'Missing fixture ' || p_name);
    exception when others then
      rollback;
      execute immediate 'alter trigger biu_logger_prefs enable';
      raise;
    end;
    execute immediate 'alter trigger biu_logger_prefs enable';
  end;

  procedure restore_pref(p_name varchar2, p_value varchar2) is
  begin
    if p_value is null then
      delete from logger_prefs where pref_type = 'LOGGER' and pref_name = p_name;
    else
      logger.set_pref('LOGGER', p_name, p_value);
    end if;
  end;

  procedure cleanup is
  begin
    delete from logger_logs where scope = l_scope;
    restore_pref('PURGE_MIN_LEVEL', l_min);
    restore_pref('PURGE_AFTER_DAYS', l_days);
    restore_pref('PURGE_AFTER_DAYS_ERROR', l_error_days);
    restore_pref('PURGE_AFTER_DAYS_DEBUG', l_debug_days);
    commit;
    logger.set_level(l_level);
  end;
begin
  logger.set_level(' eRrOr ');
  verify(logger.ok_to_log('error') and not logger.ok_to_log('warning'), 'Mixed case set_level');
  logger.set_level(logger.g_debug);
  verify(logger.ok_to_log(logger.g_debug), 'Numeric set_level');
  verify(logger.ok_to_log('ERROR') and not logger.ok_to_log('16'), 'threshold and name overload');
  logger.set_pref('LOGGER', 'LEVEL', ' dEbUg ');
  verify(logger.get_pref('LEVEL') = 'DEBUG', 'LEVEL normalization');
  verify(logger.convert_level_char_to_num('DEUBG') = -1, '3.1.1 sentinel');
  verify(logger.convert_level_char_to_num('debug') = -1, '3.1.1 exact names');
  verify(logger.ok_to_log(' DeBuG '), 'Mixed case gate');
  verify(not logger.ok_to_log('DEUBG'), 'Unknown name');
  verify(not logger.ok_to_log(l_null_name), 'NULL name');
  verify(not logger.ok_to_log(l_null), 'NULL gate');
  verify(not logger.ok_to_log(-1), 'Negative gate');
  verify(not logger.ok_to_log(3), 'Gap gate');
  verify(not logger.ok_to_log(1.5), 'Fraction gate');
  logger.set_pref('LOGGER', 'PURGE_MIN_LEVEL', ' dEbUg ');
  verify(logger.get_pref('PURGE_MIN_LEVEL') = 'DEBUG', 'PURGE_MIN_LEVEL normalization');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_DEBUG', '2');
  delete from logger_prefs where pref_type = 'LOGGER' and pref_name = 'PURGE_AFTER_DAYS_ERROR';
  seed(logger.g_permanent, 100);
  seed(logger.g_error, 100);
  seed(logger.g_debug, 3);
  seed(logger.g_debug, 2);
  commit;

  reject('typo');
  reject('blank');
  reject('sentinel');
  reject('gap');
  reject('fraction');
  reject('null number');
  reject('bad days');
  reject('zero');
  reject('decimal');
  reject('malformed');
  reject('preference');
  reject('numeric threshold');
  reject('numeric purge');
  reject('level');
  reject('invalid numeric level');
  reject('blank preference');
  verify(logger.get_pref('LEVEL') = 'DEBUG' and logger.get_pref('PURGE_MIN_LEVEL') = 'DEBUG',
    'Rejected values must leave preferences unchanged');
  legacy_pref('PURGE_MIN_LEVEL', 'DEUBG');
  reject('stored');
  delete from logger_prefs where pref_type = 'LOGGER' and pref_name = 'PURGE_MIN_LEVEL';
  commit;
  reject('missing');
  logger.set_pref('LOGGER', 'PURGE_MIN_LEVEL', 'debug');
  commit;
  legacy_pref('PURGE_AFTER_DAYS_DEBUG', '-1');
  reject('late error');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_DEBUG', '2');
  commit;

  logger.purge;
  verify(remaining(logger.g_error) = 1, 'Minimum must still protect ERROR');
  verify(remaining(logger.g_debug) = 1, 'Per-level cutoff must keep the UTC boundary');
  logger.purge('101', ' eRrOr ');
  verify(remaining(logger.g_error) = 1, 'Explicit fallback days');
  logger.purge(1, logger.g_off);
  verify(remaining(logger.g_error) = 0, 'Eligible ERROR');
  verify(remaining(logger.g_debug) = 1, 'Level days override argument');
  verify(remaining(logger.g_permanent) = 1, 'PERMANENT');

  -- Neither DEBUG/7 nor ERROR/90 deletes this ERROR. Mixing ERROR/7 does.
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '7');
  seed(logger.g_error, 60);
  seed(logger.g_debug, 3);
  commit;
  savepoint before_policy;
  logger.set_pref('LOGGER', 'PURGE_MIN_LEVEL', 'ERROR');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '90');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_DEBUG', '90');
  logger.purge;
  verify(logger.get_pref('PURGE_MIN_LEVEL') = 'ERROR', 'Caller still sees pending threshold');
  rollback to before_policy;
  verify(remaining(logger.g_error) = 1, 'Pending threshold must not mix with committed days');
  verify(remaining(logger.g_debug) = 1, 'Committed per-level days must apply despite caller rollback');
  verify(logger.get_pref('PURGE_MIN_LEVEL') = 'DEBUG', 'Purge must not commit caller preferences');

  logger.set_pref('LOGGER', 'PURGE_MIN_LEVEL', 'ERROR');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '90');
  seed(logger.g_error, 100);
  commit;
  logger.purge;
  verify(remaining(logger.g_error) = 1, 'Committed ERROR/90 must delete only the older error');
  savepoint before_days;
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '7');
  logger.purge(p_purge_min_level => logger.g_error);
  rollback to before_days;
  verify(remaining(logger.g_error) = 1, 'Numeric purge must ignore pending global days');
  logger.purge('7', l_null_name);
  verify(remaining(logger.g_error) = 0, 'NULL text threshold uses committed minimum');
  cleanup;
  dbms_output.put_line('Level and purge checks passed: ' || l_checks);
exception when others then
  cleanup;
  raise;
end;
/

-- Dedicated test owner only. Central levels for a scope and everything below it.
set serveroutput on size unlimited
declare
  l_level logger_prefs.pref_value%type;
  l_count number;
  -- A failed precondition must not remove rules that belong to someone else.
  l_started boolean := false;
  l_text clob;
  l_utc date := cast(sys_extract_utc(systimestamp) as date);
  procedure verify(p_ok boolean, p_label varchar2) is
  begin
    if not nvl(p_ok, false) then raise_application_error(-20166, p_label); end if;
  end;
  -- Highest level that the scope lets through.
  procedure expect(p_level varchar2, p_scope varchar2, p_label varchar2) is
    l_found varchar2(20) := 'OFF';
  begin
    for r in (select column_value name from table(sys.odcivarchar2list('PERMANENT','ERROR','WARNING','INFORMATION','DEBUG'))) loop
      if logger.ok_to_log(r.name, p_scope) then l_found := r.name; end if;
    end loop;
    if l_found <> p_level then
      raise_application_error(-20166, p_label || ': expected ' || p_level || ', found ' || l_found);
    end if;
  end;
  procedure expire(p_scope varchar2) is
    pragma autonomous_transaction;
  begin
    update logger_scope_levels set expires_utc = l_utc - 1/24 where scope = p_scope;
    commit;
  end;
  procedure rejects(p_scope varchar2, p_level varchar2, p_hours number) is
  begin
    logger.set_scope_level(p_scope, p_level, p_hours);
    raise_application_error(-20166, 'accepted ' || p_scope || '/' || p_level || '/' || p_hours);
  exception when others then
    if sqlcode <> -20000 then raise; end if;
  end;
  procedure insert_expired_crowd is
    pragma autonomous_transaction;
  begin
    insert into logger_scope_levels(scope, logger_level, expires_utc)
      select 'expired.long.scope.' || level, 'DEBUG', date '2020-01-01' from dual connect by level <= 40;
    insert into logger_scope_levels(scope, logger_level) values ('orders', 'DEBUG');
    commit;
  end;
  procedure clear_rules is
    pragma autonomous_transaction;
  begin
    delete from logger_scope_levels;
    commit;
  end;
  procedure cleanup is
  begin
    if not l_started then return; end if;
    logger.reset_session;
    dbms_session.set_nls('nls_comp', 'binary');
    dbms_session.clear_identifier;
    logger.unset_client_level('TEST_SCOPE');
    clear_rules;
    if l_level is not null then logger.set_level(l_level); end if;
  end;
begin
  select pref_value into l_level from logger_prefs where pref_type = 'LOGGER' and pref_name = 'LEVEL';
  select count(*) into l_count from logger_scope_levels;
  verify(l_count = 0, 'needs an installation without scope levels');
  select count(*) into l_count from logger_prefs_by_client_id where client_id = 'TEST_SCOPE';
  verify(l_count = 0, 'needs an installation without the client override TEST_SCOPE');
  l_started := true;
  logger.reset_session;
  logger.set_level('ERROR');

  -- Raise a subtree and lower a part of it.
  logger.set_scope_level('Orders', 'debug', 2);
  logger.set_scope_level('orders.poll', logger.g_error, null);
  expect('DEBUG', 'orders', 'node');
  expect('DEBUG', 'ORDERS.invoice.tax', 'descendant');
  expect('ERROR', 'orders.poll', 'longer rule');
  expect('ERROR', 'orders.poll.fast', 'below the longer rule');
  expect('DEBUG', 'orders.polling', 'point boundary of the child');
  expect('ERROR', 'orders2', 'point boundary');
  expect('ERROR', 'billing', 'other scope');
  expect('ERROR', null, 'no scope');
  logger.log('raised', 'orders.invoice');
  verify(logger.last_log_status = 'STORED', 'raised call');
  logger.log('lowered', 'orders.poll');
  verify(logger.last_log_status = 'SKIPPED', 'lowered call');
  logger.set_scope_level('a_b', 'DEBUG', 1);
  expect('ERROR', 'axb', 'literal underscore');

  -- Session filters still come first.
  logger.deny_scope('orders.%');
  expect('OFF', 'orders.invoice', 'denied scope');
  logger.clear_scope_filters;

  -- An active client override wins, whatever its level.
  dbms_session.set_identifier('TEST_SCOPE');
  expect('DEBUG', 'orders', 'identifier without override');
  logger.set_level('DEBUG', 'TEST_SCOPE');
  expect('DEBUG', 'orders.poll', 'client sees the lowered scope');
  logger.set_level('WARNING', 'TEST_SCOPE');
  expect('WARNING', 'orders', 'client limits the raised scope');
  logger.set_level('OFF', 'TEST_SCOPE');
  expect('OFF', 'orders', 'client OFF');
  logger.set_level('OFF', 'TEST_SCOPE', p_client_id_expire_hours => 0);
  expect('DEBUG', 'orders', 'expired override');
  logger.unset_client_level('TEST_SCOPE');
  dbms_session.clear_identifier;

  -- OFF is a level like any other.
  logger.set_level('OFF');
  expect('DEBUG', 'orders', 'scope replaces global OFF');
  expect('OFF', 'billing', 'global OFF');
  logger.set_scope_level('orders', 'OFF', 2);
  logger.set_scope_level('orders.poll', 'DEBUG', 2);
  logger.set_level('DEBUG');
  expect('OFF', 'orders.invoice', 'parent OFF');
  expect('DEBUG', 'orders.poll', 'child replaces parent OFF');
  -- An expired rule gives way to the next one without a cleanup job.
  expire('orders.poll');
  expect('OFF', 'orders.poll', 'expired child');
  expire('orders');
  expect('DEBUG', 'orders.poll', 'all expired');
  logger.set_level('PERMANENT');
  expect('PERMANENT', 'orders', 'global PERMANENT');

  -- The next change removes expired rows. The limit counts active rules only.
  logger.set_scope_level('limit.1', 'DEBUG', 1);
  select count(*) into l_count from logger_scope_levels where scope like 'orders%';
  verify(l_count = 0, 'expired rows removed');
  clear_rules;
  expect('PERMANENT', 'limit.1', 'last rule deleted');
  for i in 1 .. 32 loop
    logger.set_scope_level('limit.' || i || '.' || rpad('x', 990, 'x'), 'DEBUG', null);
  end loop;
  expect('DEBUG', 'limit.32.' || rpad('x', 990, 'x'), 'full table of long names');
  logger.set_scope_level('limit.1.' || rpad('x', 990, 'x'), 'ERROR', 1);
  rejects('one.more', 'DEBUG', 1);
  clear_rules;

  -- Expired rows added by direct DML do not displace an active rule.
  insert_expired_crowd;
  expect('DEBUG', 'orders.load', 'active rule among expired rows');
  clear_rules;

  -- The revision of a rolled back change must not come back for other rules.
  logger.set_scope_level('revision', 'DEBUG', null);
  update logger_scope_levels set logger_level = 'OFF';
  expect('OFF', 'revision', 'own uncommitted change');
  rollback;
  expect('DEBUG', 'revision', 'rolled back change');
  update logger_scope_levels set logger_level = 'OFF';
  expect('OFF', 'revision', 'second uncommitted change');
  rollback;
  logger.set_scope_level('revision', 'ERROR', null);
  expect('ERROR', 'revision', 'change after the rollback');
  clear_rules;
  select scope_revision into l_count from logger_prefs where pref_type = 'LOGGER' and pref_name = 'LEVEL';
  verify(l_count = 0, 'no revision without rules');

  -- Exact names also with a linguistic comparison.
  logger.set_level('ERROR');
  dbms_session.set_nls('nls_comp', 'linguistic');
  dbms_session.set_nls('nls_sort', 'binary_ai');
  logger.set_scope_level(unistr('order\00E9'), 'DEBUG', 1);
  expect('DEBUG', unistr('order\00E9.x'), 'exact name');
  expect('ERROR', 'ordere.x', 'similar name');
  logger.set_scope_level('ordere', 'DEBUG', 1);
  logger.unset_scope_level(unistr('order\00E9'));
  expect('DEBUG', 'ordere.x', 'changed rule');
  expect('ERROR', unistr('order\00E9.x'), 'removed similar rule');
  dbms_session.set_nls('nls_comp', 'binary');
  dbms_session.set_nls('nls_sort', 'binary');
  clear_rules;

  rejects(null, 'DEBUG', 1); rejects(rpad('x', 1001, 'x'), 'DEBUG', 1);
  rejects('orders.', 'DEBUG', 1); rejects('orders.%', 'DEBUG', 1);
  rejects('orders', 'LOUD', 1); rejects('orders', null, 1); rejects('orders', 'APEX', 1); rejects('orders', '3', 1);
  rejects('orders', 'DEBUG', 0); rejects('orders', 'DEBUG', -1);

  -- The buffer uses the same decision.
  logger.set_scope_level('quiet', 'OFF', 1);
  logger.set_scope_level('loud', 'DEBUG', 1);
  logger.begin_buffer;
  logger.log('off entry', 'quiet.x');
  logger.log('stored entry', 'loud.x');
  verify(logger.last_log_status = 'STORED', 'stored with buffer');
  logger.log('suppressed entry', 'other');
  l_text := logger.buffer_snapshot;
  verify(dbms_lob.instr(l_text, 'off entry') = 0 and dbms_lob.instr(l_text, 'stored entry') > 0
    and dbms_lob.instr(l_text, 'suppressed entry') > 0, 'buffer');

  -- Changes are independent of the caller's transaction and are recorded.
  savepoint before_rule;
  logger.set_scope_level('audit', 'DEBUG', null);
  rollback to before_rule;
  expect('DEBUG', 'audit', 'survives rollback');
  logger.unset_scope_level('Audit');
  expect('ERROR', 'audit', 'removed');
  select count(*) into l_count from logger_logs
   where text like 'Log level set to DEBUG for scope: audit, expires: never by Host%'
      or text like 'Log level removed for scope: audit by Host%';
  verify(l_count >= 2, 'administration entries');
  cleanup;
  dbms_output.put_line('Scope level checks passed');
exception when others then
@@cleanup_on_failure.sql
end;
/

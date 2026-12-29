-- Run in a disposable Logger owner mapped to a dedicated APEX test workspace.
-- Arguments: workspace, application ID, page ID, writable application item.
set verify off
set serveroutput on
declare
  l_level logger_prefs.pref_value%type;
  l_session boolean := false;
  l_main boolean := false;
  l_snapshot boolean := false;
  l_before number := logger.log_failure_count;
  l_count number;
  l_id number;
  procedure check_result(p_ok boolean, p_label varchar2) is
  begin
    if p_ok then return; end if;
    raise_application_error(-20146, p_label || ' status=' || logger.last_log_status ||
      ' code=' || logger.last_log_error_code || ' id=' || logger.last_log_id);
  end;
  -- Expected text follows the ID substitution. EXTRA must stay empty when
  -- the resulting message fits into TEXT.
  procedure check_long_text(p_text varchar2, p_in_extra boolean, p_label varchar2) is
    l_expected varchar2(32767);
    l_text logger_logs.text%type;
    l_extra logger_logs.extra%type;
  begin
    logger.log_apex_items(p_text, 'test.apex.long', 'APP');
    l_id := logger.last_log_id;
    check_result(l_id is not null and logger.last_log_status = 'STORED', p_label || ' status');
    l_expected := replace(p_text, '%s1', l_id);
    check_result((lengthb(l_expected) > 4000) = p_in_extra, p_label || ' fixture length');
    select text, extra into l_text, l_extra from logger_logs where id = l_id;
    if p_in_extra then
      check_result(l_text = 'Text moved to EXTRA column'
        and dbms_lob.compare(l_extra, to_clob(l_expected)) = 0, p_label || ' EXTRA');
    else
      check_result(l_text = l_expected and l_extra is null, p_label || ' TEXT');
    end if;
    select count(*) into l_count from logger_logs_apex_items
      where log_id = l_id and item_name = upper('&4');
    check_result(l_count = 1, p_label || ' snapshot');
  end;
  -- The main row keeps its unformatted message and no item survives.
  procedure check_long_failure(p_text varchar2, p_scope varchar2, p_code number, p_label varchar2) is
    l_failures number := logger.log_failure_count;
  begin
    logger.log_apex_items(p_text, p_scope, 'APP');
    l_id := logger.last_log_id;
    check_result(l_id is not null and logger.last_log_status = 'SNAPSHOT_FAILED'
      and logger.last_log_error_code = p_code
      and logger.log_failure_count = l_failures + 1, p_label || ' status');
    select count(*) into l_count from logger_logs l
      where l.id = l_id and l.text = 'Text moved to EXTRA column'
        and dbms_lob.compare(l.extra, to_clob(p_text)) = 0
        and not exists (select null from logger_logs_apex_items i where i.log_id = l.id);
    check_result(l_count = 1, p_label || ' rollback');
  end;
  procedure cleanup is
    l_error varchar2(4000);
  begin
    begin
      if l_snapshot then execute immediate 'drop trigger test_apex_reject_snapshot'; end if;
    exception when others then l_error := coalesce(l_error, sqlerrm);
    end;
    begin
      if l_main then execute immediate 'drop trigger test_apex_reject_main'; end if;
    exception when others then l_error := coalesce(l_error, sqlerrm);
    end;
    begin
      if l_level is not null then logger.set_level(l_level); end if;
    exception when others then l_error := coalesce(l_error, sqlerrm);
    end;
    begin
      if l_session then
        apex_session.delete_session;
        -- A failed assertion otherwise rolls back session deletion on client exit.
        commit;
      end if;
    exception when others then l_error := coalesce(l_error, sqlerrm);
    end;
    if l_error is not null then raise_application_error(-20161, substr(l_error,1,500)); end if;
  end;
  procedure run_test is
  begin
    select pref_value into l_level from logger_prefs where pref_type='LOGGER' and pref_name='LEVEL';
    apex_util.set_workspace('&1');
    apex_session.create_session(&2, &3, 'LOGGER_TEST');
    l_session := true;
    apex_util.set_session_state('&4', 'logger-probe');
    execute immediate q'~create trigger test_apex_reject_main
  before insert on logger_logs for each row
  when (new.scope = 'test.apex.reject')
  begin
    raise_application_error(-20144, 'forced main insert failure');
  end;~';
    l_main := true;
    execute immediate q'~create trigger test_apex_reject_snapshot
  before insert on logger_logs_apex_items for each row
  declare
    l_scope logger_logs.scope%type;
  begin
    select scope into l_scope from logger_logs where id = :new.log_id;
    if l_scope = 'test.apex.snapshot' then
      raise_application_error(-20145, 'forced snapshot failure');
    end if;
  end;~';
    l_snapshot := true;
    logger.set_level('DEBUG');
    savepoint caller_work;
    logger.log_apex_items('probe %s1', 'test.apex.ok', 'APP');
    l_id := logger.last_log_id;
    select count(*) into l_count from logger_logs_apex_items where log_id = l_id
      and app_session = apex_application.g_instance
      and item_name = upper('&4') and dbms_lob.compare(item_value, 'logger-probe') = 0;
    check_result(l_count = 1 and logger.last_log_status = 'STORED', 'control snapshot');
    logger.log_apex_items('probe %s1', 'test.apex.reject', 'APP');
    check_result(logger.last_log_id is null and logger.last_log_status = 'INSERT_FAILED'
      and logger.last_log_error_code = -20144 and logger.log_failure_count = l_before + 1, 'main insert');
    logger.log_apex_items('probe %s1', 'test.apex.snapshot', 'APP');
    l_id := logger.last_log_id;
    check_result(l_id is not null and logger.last_log_status = 'SNAPSHOT_FAILED'
      and logger.last_log_error_code = -20145 and logger.log_failure_count = l_before + 2, 'snapshot failure');
    select count(*) into l_count from logger_logs l where l.id = l_id and l.text = 'probe %s1'
      and not exists (select null from logger_logs_apex_items i where i.log_id = l.id);
    check_result(l_count = 1, 'main row intact and snapshot rolled back');
    -- A commit or full rollback in the caller's transaction would erase this savepoint.
    rollback to caller_work;
    logger.log_apex_items('recovered %s1', 'test.apex.recovered', 'APP');
    check_result(logger.last_log_id <> l_id and logger.last_log_status = 'STORED'
      and logger.last_log_error_code is null and logger.log_failure_count = l_before + 2, 'recovery status');
    l_id := logger.last_log_id;
    select count(*) into l_count from logger_logs l join logger_logs_apex_items i on i.log_id = l.id
      where l.id = l_id and l.text = 'recovered ' || l_id and i.item_name = upper('&4')
        and i.app_session = apex_application.g_instance and dbms_lob.compare(i.item_value, 'logger-probe') = 0;
    check_result(l_count = 1, 'recovery snapshot');
    check_long_text(rpad('x', 5000, 'x') || ' %s1', true, 'long with ID');
    check_long_text(rpad('x', 5000, 'x'), true, 'long without ID');
    check_long_text('20%discount %sales% 100%% %s2', false, 'other percent signs');
    check_long_text(rpad('x', 4000, 'x'), false, 'at the limit');
    -- A four-digit ID is longer than its placeholder.
    while l_id < 1000 loop
      select logger_logs_seq.nextval into l_id from dual;
    end loop;
    check_long_text(rpad('x', 3997, 'x') || '%s1', true, 'grows past limit');
    check_long_text(rpad('x', 32763, 'x') || '%s1', true, 'near maximum');
    check_long_failure(rpad('x', 32764, 'x') || '%s1', 'test.apex.long', -6502, 'above maximum');
    check_long_failure(rpad('x', 5000, 'x') || ' %s1', 'test.apex.snapshot', -20145, 'long snapshot failure');
    -- The item gate ends at TIMING. The entry-type label APEX lies above it.
    logger.log_apex_items('skipped', 'test.apex.label', 'APP', p_level => logger.g_apex);
    select count(*) into l_count from logger_logs where scope = 'test.apex.label';
    check_result(l_count = 0 and logger.last_log_status = 'SKIPPED', 'APEX label skipped');
    begin
      logger.log_apex_items(p_item_type => 'BAD_TYPE');
      raise_application_error(-20147, 'missing validation');
    exception when others then
      if sqlcode <> -20000 then raise; end if;
    end;
  end;
begin
  begin
    run_test;
  exception when others then
@@cleanup_on_failure.sql
  end;
  cleanup;
  dbms_output.put_line('APEX isolation checks passed');
end;
/

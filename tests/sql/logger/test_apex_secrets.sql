-- Disposable application described in tests/README.md. No production data.
set serveroutput on
set verify off
declare
  l_level logger_prefs.pref_value%type;
  l_session boolean := false;
  l_count number;
  l_names sys.odcivarchar2list := sys.odcivarchar2list('LOGGER_RESTRICTED','LOGGER_PRIVATE',
    'P1_PASSWORD','P1_ENC','P1_REST','P1_PRIVATE','P1_HIDDEN','P1_FILE');
  l_choices sys.odcivarchar2list := sys.odcivarchar2list('P1_CHOICE_LOV','P1_CHOICE_CHECK','P1_CHOICE_SHUTTLE',
    'P1_CHOICE_ONE','P1_CHOICE_MANY','P1_CHOICE_COMBO');
  procedure snapshot(p_type varchar2, p_expected number,
    p_include_nulls boolean default true, p_key varchar2 default 'visible') is
    l_id number;
  begin
    logger.log_apex_items('item probe %s1', 'test.secrets', p_type, p_log_null_items => p_include_nulls);
    l_id := logger.last_log_id;
    if l_id is null or nvl(logger.last_log_status,'?') <> 'STORED' then
      raise_application_error(-20155,'snapshot failed ' || logger.last_log_error_code);
    end if;
    select count(*) into l_count from logger_logs_apex_items where log_id = l_id;
    if l_count <> p_expected then raise_application_error(-20156,'unexpected count for ' || p_type || ' ' || l_count); end if;
    select count(distinct item_name) into l_count from logger_logs_apex_items where log_id = l_id
      and app_session = apex_application.g_instance
      and ((item_name = 'LOGGER_PROBE' and p_type in ('APP','ALL') and dbms_lob.compare(item_value, 'visible') = 0)
        or (item_name = 'P1_KEY' and p_type in ('PAGE','1','ALL')
          and ((item_value is null and p_key is null) or dbms_lob.compare(item_value, p_key) = 0)));
    if l_count <> p_expected then raise_application_error(-20157,'unexpected item in ' || p_type); end if;
    select count(*) into l_count from logger_logs where id = l_id
      and (instr(text, 'synthetic-secret') > 0 or instr(extra, 'synthetic-secret') > 0);
    if l_count <> 0 then raise_application_error(-20158,'secret leaked into main row'); end if;
  end;
  procedure cleanup is
    l_error varchar2(4000);
  begin
    begin
      if l_session then logger.reset_session; end if;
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
    apex_session.create_session(&2, 1, 'LOGGER_TEST');
    l_session := true;
    logger.set_level('DEBUG');
    apex_util.set_session_state('LOGGER_PROBE','visible');
    apex_util.set_session_state('P1_KEY','visible');
    for i in 1 .. l_names.count loop
      apex_util.set_session_state(l_names(i),'synthetic-secret-' || i);
      if nvl(v(l_names(i)),'missing') <> 'synthetic-secret-' || i then
        raise_application_error(-20159,'missing test value for ' || l_names(i));
      end if;
    end loop;
    -- Excluded until reset_session, so the counts below stay simple.
    for i in 1 .. l_choices.count loop
      apex_util.set_session_state(l_choices(i),'choice');
      logger.exclude_apex_item(l_choices(i));
    end loop;
    logger.exclude_apex_item('logger_private');
    logger.exclude_apex_item('P1_PRIVATE');
    snapshot('ALL',2);
    snapshot('ALL',2,p_include_nulls => false);
    snapshot('APP',1);
    snapshot('PAGE',1);
    snapshot('1',1);
    snapshot('99999',0);
    apex_util.set_session_state('P1_KEY',to_char(null));
    snapshot('PAGE',1,p_key => null);
    snapshot('PAGE',0,p_include_nulls => false,p_key => null);
    logger.reset_session;
    logger.log_apex_items(p_item_type => '1');
    select count(*) into l_count from logger_logs_apex_items where log_id = logger.last_log_id
      and item_name like 'P1\_CHOICE\_%' escape '\' and dbms_lob.compare(item_value,'choice') = 0;
    if l_count <> l_choices.count then raise_application_error(-20162,'missing selection items, found ' || l_count); end if;
    apex_util.set_session_state('LOGGER_PRIVATE','safe after reset');
    logger.log_apex_items(p_item_type => 'APP');
    declare
      l_id number := logger.last_log_id;
    begin
      select count(*) into l_count from logger_logs_apex_items where log_id = l_id and item_name = 'LOGGER_PRIVATE'
        and app_session = apex_application.g_instance and dbms_lob.compare(item_value,'safe after reset') = 0;
      if l_count <> 1 then raise_application_error(-20160,'exclusion survived reset'); end if;
      select count(*) into l_count from logger_logs_apex_items where log_id = l_id
        and (item_name = 'LOGGER_RESTRICTED' or instr(item_value,'synthetic-secret') > 0);
      if l_count <> 0 then raise_application_error(-20158,'protected value after reset'); end if;
    end;
  end;
begin
  begin
    run_test;
  exception when others then
@@cleanup_on_failure.sql
  end;
  cleanup;
  dbms_output.put_line('APEX metadata and exclusions passed');
end;
/

-- Exercise both HTML sinks without depending on APEX or a web server.
set serveroutput on size unlimited
set define off
declare
  c_client constant varchar2(64) := 'client<test>&"' || chr(39);
  c_encoded constant varchar2(128) := 'client&lt;test&gt;&amp;&quot;&#39;';
  l_names owa.vc_arr;
  l_values owa.vc_arr;
  l_protect varchar2(255);
  l_history varchar2(255) := nvl(logger.get_pref('ERROR_HISTORY'), '0');
  l_expires date;

  procedure check_output(p_format varchar2, p_http boolean, p_html boolean, p_expected varchar2 default null) is
    l_lines htp.htbuf_arr;
    l_count integer := 100;
    l_status integer;
    l_line varchar2(32767);
    l_text varchar2(32767);
    l_expected varchar2(255);
  begin
    logger.status(p_format);
    if p_http then
      owa.get_page(l_lines, l_count);
      for i in 1 .. l_count loop
        l_text := l_text || l_lines(i);
      end loop;
    else
      loop
        dbms_output.get_line(l_line, l_status);
        exit when l_status <> 0;
        l_text := l_text || l_line;
      end loop;
    end if;
    if p_expected is not null then
      l_expected := p_expected;
    elsif p_html then
      l_expected := '<strong>' || c_encoded || '</strong>';
    else
      l_expected := c_client;
    end if;
    if l_text is null or instr(l_text, l_expected) = 0
       or (p_html and instr(l_text, c_client) > 0) then
      raise_application_error(-20101, 'Unexpected status output for ' || nvl(p_format, 'auto'));
    end if;
  end;

  procedure cleanup is
  begin
    dbms_session.clear_identifier;
    logger.unset_client_level(c_client);
    logger.unset_scope_level('test.status.forever');
    logger.unset_scope_level('test.status.hours');
    logger.set_pref('LOGGER', 'ERROR_HISTORY', l_history);
    commit;
  end;
begin
  dbms_session.set_identifier(c_client);
  logger.set_level('DEBUG', p_client_id => c_client);
  check_output('DBMS_OUTPUT', false, false);
  savepoint before_missing_prefs;
  delete from logger_prefs where pref_type='LOGGER' and pref_name in ('LEVEL','PREF_BY_CLIENT_ID_EXPIRE_HOURS');
  check_output('DBMS_OUTPUT', false, false, 'MISSING: LOGGER.LEVEL');
  check_output('DBMS_OUTPUT', false, false, 'MISSING: LOGGER.PREF_BY_CLIENT_ID_EXPIRE_HOURS');
  rollback to before_missing_prefs;
  -- Administrative calls check the committed value, so show that one.
  l_protect := logger.get_pref('PROTECT_ADMIN_PROCS');
  logger.set_pref('LOGGER','PROTECT_ADMIN_PROCS',case l_protect when 'TRUE' then 'FALSE' else 'TRUE' end);
  check_output('DBMS_OUTPUT', false, false, 'Protect Admin Procedures : ' || l_protect);
  rollback to before_missing_prefs;
  logger.set_scope_level('test.status.forever', 'DEBUG', null);
  logger.set_scope_level('test.status.hours', 'OFF', 2);
  logger.set_pref('LOGGER', 'ERROR_HISTORY', '7');
  commit;
  check_output('DBMS_OUTPUT', false, false, 'test.status.forever = DEBUG, expires: never');
  select expires_utc into l_expires from logger_scope_levels where scope = 'test.status.hours';
  if l_expires is null or abs(l_expires - cast(sys_extract_utc(systimestamp) as date) - 2/24) > 1/24 then
    raise_application_error(-20101, 'Unexpected scope level expiry');
  end if;
  check_output('DBMS_OUTPUT', false, false, 'test.status.hours = OFF, expires: '
    || to_char(l_expires, 'yyyy-mm-dd hh24:mi:ss', 'nls_calendar=gregorian') || ' UTC');
  check_output('DBMS_OUTPUT', false, false, ': 7 calls');
  check_output(' sql-Developer ', false, true);
  l_names(1) := 'HTTP_HOST';
  l_values(1) := 'localhost';
  owa.init_cgi_env(1, l_names, l_values);
  check_output('HTTP', true, true);
  check_output('hTmL', true, true);
  check_output(null, true, true);
  cleanup;
  dbms_output.put_line('Status checks passed (plain text, SQL Developer, HTTP, HTML, auto)');
exception when others then
@@cleanup_on_failure.sql
end;
/
set define on

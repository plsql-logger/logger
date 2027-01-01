-- Dedicated test owner only. Starts the entry numbers shortly before their limit.
set serveroutput on size unlimited
variable body clob
variable failed varchar2(4000)
declare
  l_body clob := 'create or replace ';
begin
  for r in (select text from user_source where name = 'LOGGER_BUFFER' and type = 'PACKAGE BODY' order by line) loop
    l_body := l_body || r.text;
  end loop;
  :body := l_body;
  if instr(l_body, 'g_sequence := 0;') = 0 then raise_application_error(-20100, 'Reset not found'); end if;
  execute immediate replace(l_body, 'g_sequence := 0;', 'g_sequence := 2147483647 - 30;');
end;
/
-- One unhandled ORA-04068 can be necessary after the change.
whenever sqlerror continue
begin logger.begin_buffer; end;
/
whenever sqlerror exit failure
set serveroutput on size unlimited
declare
  l_level logger_prefs.pref_value%type := logger.get_pref('LEVEL');
  l_text clob;
  l_id number;
  l_rows varchar2(4000);
  procedure verify(p_ok boolean, p_label varchar2) is
  begin
    if not nvl(p_ok, false) then raise_application_error(-20100, p_label); end if;
  end;
begin
  logger.reset_session;
  logger.set_level('ERROR');
  logger.begin_buffer(p_max_entries => 10);
  for i in 1 .. 100 loop
    logger.log('call ' || i || '.');
  end loop;
  l_text := logger.buffer_snapshot;
  verify(regexp_count(l_text, '^  call ', 1, 'm') = 10
    and regexp_like(l_text, 'call 91\..*call 92\..*call 99\..*call 100\.', 'n'), 'entries: ' || dbms_lob.substr(l_text, 1500));
  verify(l_text like '%Entries: 10 | Evicted: 2147483707 %Dropped: 0%' and l_text like '%#2147483708 %#2147483717 %',
    'numbers: ' || dbms_lob.substr(l_text, 1500));
  logger.end_buffer;

  logger.set_pref('LOGGER', 'ERROR_HISTORY', '5');
  for e in 1 .. 15 loop
    for i in 1 .. 5 loop logger.log(e || '-' || i, 'hist.sequence'); end loop;
    l_id := logger.log_error('error', 'hist.sequence');
    select listagg(text, ' ') within group (order by id) into l_rows
      from logger_logs where extra like 'History of log entry ' || l_id || chr(10) || '%';
    verify(l_rows = e || '-1 ' || e || '-2 ' || e || '-3 ' || e || '-4 ' || e || '-5', 'history ' || e || ': ' || l_rows);
  end loop;
  logger.set_pref('LOGGER', 'ERROR_HISTORY', '0');
  logger.reset_session;
  logger.set_level(l_level);
  delete from logger_logs where scope = 'hist.sequence';
  commit;
exception when others then
  -- Restore the body below before reporting the failure.
  :failed := substr(sqlerrm, 1, 1900);
  rollback;
  logger.set_pref('LOGGER', 'ERROR_HISTORY', '0');
  logger.reset_session;
  logger.set_level(l_level);
end;
/
begin
  execute immediate :body;
end;
/
whenever sqlerror continue
begin logger.begin_buffer; end;
/
whenever sqlerror exit failure
set serveroutput on size unlimited
begin
  if :failed is not null then raise_application_error(-20100, :failed); end if;
  logger.begin_buffer;
  logger.log('restored');
  if nvl(instr(logger.buffer_snapshot, '#1 '), 0) = 0 then raise_application_error(-20100, 'Body not restored'); end if;
  logger.reset_session;
  dbms_output.put_line('Buffer number range checks passed');
end;
/

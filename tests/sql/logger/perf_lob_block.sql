-- Internal include for perf_lob.sql. All counters are session deltas except
-- SecureFile used blocks, which require exclusive use of this test table.
declare
  c_calls constant pls_integer := 50;
  c_warm constant pls_integer := 5;
  sizes sys.odcinumberlist := sys.odcinumberlist(
    0,1024,1900,1975,1983,1984,1985,1986,1990,2000,2048,4096);
  segment user_lobs.segment_name%type;
  type counters is table of number index by varchar2(64);
  first_stats counters;
  last_stats counters;

  procedure snapshot(dest out counters) is
  begin
    for s in (select name, value from v$mystat join v$statname using (statistic#)
               where name in ('redo size','session logical reads','physical read total bytes',
                              'physical write total bytes','physical writes direct (lob)',
                              'user commits','redo synch writes')) loop
      dest(s.name) := s.value;
    end loop;
  end;

  function used_blocks return number is
    a number; b number; used number; d number; e number; f number; g number; h number;
  begin
    dbms_space.space_usage(user,segment,'LOB',a,b,used,d,e,f,g,h);
    return used;
  end;

  function micros(t interval day to second) return number is
  begin
    return (extract(day from t)*86400 + extract(hour from t)*3600 +
            extract(minute from t)*60 + extract(second from t))*1e6;
  end;

  function avg_value(total number) return varchar2 is
  begin
    return ' ' || to_char(total / c_calls,'FM99999990.000');
  end;

  function delta(stat varchar2) return varchar2 is
  begin
    return avg_value(last_stats(stat) - first_stats(stat));
  end;

  procedure sample(r pls_integer, chars pls_integer, path varchar2) is
    scope_key varchar2(64) := 'lob_' || lower(rawtohex(sys_guid()));
    payload clob;
    started timestamp with time zone;
    elapsed number;
    insert_us number := 0;
    commit_us number := 0;
    blocks number;
    n number;

    -- Match the Logger transaction boundary, sequence, indexes and context.
    -- Only this control splits the timing. Logger runs uninstrumented.
    procedure direct_write is
      pragma autonomous_transaction;
      t0 timestamp with time zone := systimestamp;
      t1 timestamp with time zone;
      t2 timestamp with time zone;
      row_id number := logger_logs_seq.nextval;
    begin
      insert into logger_logs(id,logger_level,text,time_stamp,scope,module,action,
                              user_name,client_identifier,extra,sid,client_info)
      values(row_id,8,'probe',sys_extract_utc(systimestamp),lower(scope_key),
             sys_context('userenv','module'),sys_context('userenv','action'),user,
             sys_context('userenv','client_identifier'),payload,
             to_number(sys_context('userenv','sid')),sys_context('userenv','client_info'));
      t1 := systimestamp;
      commit;
      t2 := systimestamp;
      insert_us := insert_us + micros(t1-t0);
      commit_us := commit_us + micros(t2-t1);
    end;
  begin
    if chars > 0 then payload := to_clob(rpad('x',chars,'x')); end if;
    for i in 1 .. c_warm + c_calls loop
      if i = c_warm + 1 then
        insert_us := 0;
        commit_us := 0;
        blocks := used_blocks;
        snapshot(first_stats);
        started := systimestamp;
      end if;
      if path = 'INFO' then
        logger.log_information('probe',scope_key,payload);
      else
        direct_write;
      end if;
    end loop;
    elapsed := micros(systimestamp-started);
    snapshot(last_stats);
    blocks := used_blocks - blocks;
    select count(*) into n from logger_logs where scope = scope_key and logger_level = 8
       and call_stack is null and text = 'probe'
       and ((chars = 0 and extra is null) or dbms_lob.compare(extra,payload) = 0);
    if n <> c_calls + c_warm or logger.log_failure_count <> 0 or
       last_stats('user commits') - first_stats('user commits') <> c_calls then
      raise_application_error(-20199, path || ' chars=' || chars || ' rows=' || n ||
        ' commits=' || delta('user commits') || ' failures=' || logger.log_failure_count);
    end if;
    :samples := :samples + 1;
    dbms_output.put_line('LOB &1 ' || r || ' &2 ' || path || ' ' || chars || ' ' || c_calls ||
      avg_value(elapsed) || case when path = 'INFO' then ' - -'
        else avg_value(insert_us) || avg_value(commit_us) end ||
      delta('redo size') || delta('session logical reads') || delta('physical read total bytes') ||
      delta('physical write total bytes') || delta('physical writes direct (lob)') ||
      delta('redo synch writes') || avg_value(blocks));
  end;
begin
  select segment_name into segment from user_lobs
   where table_name = 'LOGGER_LOGS' and column_name = 'EXTRA' and cache = '&2' and logging = 'YES';
  for r in 1..2 loop
    for i in 1..sizes.count loop
      if mod(r + &1, 2) = 0 then
        sample(r,sizes(i),'INFO');
        sample(r,sizes(i),'DIRECT');
      else
        sample(r,sizes(sizes.count+1-i),'DIRECT');
        sample(r,sizes(sizes.count+1-i),'INFO');
      end if;
    end loop;
  end loop;
end;
/

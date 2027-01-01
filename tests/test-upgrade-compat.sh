#!/usr/bin/env bash
# Use 3.1.1, upgrade it and use it again. The same calls must give the same results.
# Needs an empty, disposable owner with CREATE JOB and CREATE ANY CONTEXT.
set -euo pipefail
: "${UPGRADE_CONNECT:?Set UPGRADE_CONNECT to an empty disposable owner}"
repo=$(cd "$(dirname "$0")/.." && pwd)
. "$repo/tests/lib/oracle_cli.sh"
SQL_CLI=$(oracle_sql_cmd)
. "$repo/tests/lib/legacy_311.sh"
cd "${1:?Pass the unpacked Logger build directory}"
shift
for file in logger_install.sql uninstall_logger.sql scripts/migrate_logger_logs_utc.sql; do test -s "$file"; done
if (( $# == 0 )); then
  set -- plain
  if has_partitioning "$UPGRADE_CONNECT"; then
    set -- plain interval subpartition local_pk no_fk
  else
    echo 'Skipped: partitioned log tables, not available in this edition'
  fi
fi
tmp=$(mktemp -d)
locker=
finish() {
  # Closing the pipe ends the client that holds the lock.
  [[ -z $locker ]] || { exec 3>&-; wait "$locker" || true; }
  rm -rf "$tmp"
}
trap finish EXIT
prepare_311 "$tmp/install_311.sql"

# check LABEL EXPECTED SQL. EXPECTED is ok, legacy or an error text.
check() {
  local label=$1 expected=$2 status=0 log=$tmp/log
  sql_client "$UPGRADE_CONNECT" >"$log" 2>&1 <<SQL || status=$?
whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
set serveroutput on
set linesize 32767
$3
exit success rollback
SQL
  if [[ $expected == legacy ]]; then
    if ! check_311_log <"$log" || (( status != 0 )); then
      echo "Failed: $variant: $label"; exit 1
    fi
  elif [[ $expected == ok ]]; then
    if (( status != 0 )) || grep -Eq '(ORA|PLS|SP2)-[0-9]+|Error report -|Warning: .*compilation errors' "$log"; then
      tail -30 "$log"; echo "Failed: $variant: $label"; exit 1
    fi
  # SQL*Plus can wrap an ORA message between words.
  elif (( status == 0 )) || ! grep -Fq "$expected" <<<"$(tr '\n' ' ' <"$log")"; then
    tail -30 "$log"; echo "Failed: $variant: $label. Expected rejection: $expected"; exit 1
  fi
  echo "Passed: $variant: $label"
}

install_311() {
  check 'install 3.1.1' legacy "declare n number;
begin
  select count(*) into n from user_objects;
  if n <> 0 or user in ('SYS','SYSTEM') or user <> sys_context('USERENV','CURRENT_SCHEMA') then
    raise_application_error(-20100,'Requires empty disposable owner');
  end if;
end;
/
@\"$tmp/install_311.sql\"
whenever sqlerror exit failure rollback
exec logger.set_level('DEBUG')"
}

upgrade() {
  check 'upgrade' ok '@logger_install.sql'
  check 'validate' ok 'exec validate_logger'
}

check_removed() {
  check 'nothing left behind' ok "purge recyclebin;
declare l_left varchar2(4000);
begin
  select listagg(object_type||' '||object_name, ', ') within group (order by object_name) into l_left from user_objects;
  if l_left is not null then raise_application_error(-20100,'Left: '||l_left); end if;
end;
/"
}

# Store the results of ordinary calls as run $1.
probe() {
  check "ordinary calls, run $1" ok "declare
  l_params logger.tab_param;
  l_empty logger.tab_param;
  l_clob clob := rpad('x',3000,'x');
  procedure save(p_name varchar2, p_value varchar2) is
  begin
    insert into compat values ($1, p_name, p_value);
  end;
  procedure save_row(p_name varchar2) is
    r logger_logs%rowtype;
  begin
    select * into r from logger_logs where id = (select max(id) from logger_logs where scope = 'compat');
    -- 3.1.1 appended line feeds and the error stack to the text of log_error.
    save(p_name, r.logger_level||'|'||rtrim(r.text, chr(10))||'|'||r.scope||'|'||dbms_lob.getlength(r.extra)||'|'||
      case when r.call_stack is null then 'no stack' else 'stack' end);
  end;
begin
  save('sprintf %d', logger.sprintf('%d rows', '5'));
  save('sprintf %s %d', logger.sprintf('%s has %d rows', 'T', '5'));
  save('sprintf numbered', logger.sprintf('%s2 before %s1', 'a', 'b'));
  save('sprintf missing', logger.sprintf('%s and %s', 'a'));
  save('tochar number', logger.tochar(1234));
  save('tochar date', logger.tochar(date '2024-05-05'));
  save('tochar boolean', logger.tochar(true)||logger.tochar(false));
  logger.log('view time', 'compat');
  for r in (select count(*) n from logger_logs_5_min
             where id = (select max(id) from logger_logs where text = 'view time')
             and time_stamp between cast(systimestamp as timestamp) - interval '1' minute
                                and cast(systimestamp as timestamp) + interval '1' minute) loop
    save('view shows server time', case when r.n > 0 then 'yes' else 'no' end);
  end loop;
  save('level name', logger.convert_level_num_to_char(logger.g_warning));
  save('level number', logger.convert_level_char_to_num('INFORMATION'));

  logger.append_param(l_params, 'clob', l_clob);
  logger.append_param(l_params, 'number', 42);
  logger.append_param(l_params, 'date', date '2024-05-05');
  logger.append_param(l_params, 'timestamp', timestamp '2024-05-05 12:00:00');
  logger.append_param(l_params, 'boolean', true);
  logger.append_param(l_params, 'varchar2', 'text');
  logger.append_param(l_params, 'nvarchar2', n'text');
  logger.append_param(l_params, 'nclob', to_nclob('text'));
  for i in 1..l_params.count loop
    save('append_param '||l_params(i).name, length(l_params(i).val)||'|'||substr(l_params(i).val,1,100));
  end loop;

  logger.log('log', 'compat', l_clob); save_row('log');
  logger.log_information('information', 'compat'); save_row('log_information');
  logger.log_warning('warning', 'compat'); save_row('log_warning');
  logger.log_permanent('permanent', 'compat'); save_row('log_permanent');
  logger.log_error('error', 'compat'); save_row('log_error');
  logger.log('with parameters', 'compat', null, l_params); save_row('log with parameters');

  logger.set_level('ERROR', 'compat-client');
  dbms_session.set_identifier('compat-client');
  save('client level', logger.get_pref('LEVEL'));
  logger.log('hidden', 'compat'); save_row('filtered by client level');
  dbms_session.clear_identifier;
  logger.unset_client_level('compat-client');
  save('global level', logger.get_pref('LEVEL'));
  commit;
end;
/
insert into compat select $1, 'column '||table_name||'.'||column_name, 'present'
  from user_tab_columns where table_name like 'LOGGER%';
commit;"
}

run_plain() {
  install_311
  # The legacy trigger accepts a 129-byte part. Reject it before adding columns.
  check 'overlong legacy plugin name' '128 bytes per part' "update logger_prefs
  set pref_value = rpad('P',129,'P')||'.NOTIFY'
  where pref_type='LOGGER' and pref_name='PLUGIN_FN_ERROR';
commit;
@logger_install.sql"
  check 'rejected upgrade left the legacy table intact' ok "declare n number;
begin
  select count(*) into n from user_tab_columns where table_name='LOGGER_LOGS' and column_name='REF_ID';
  if n <> 0 then raise_application_error(-20100,'Upgrade changed LOGGER_LOGS'); end if;
end;
/"
  check 'error plugin with a schema name under 3.1.1' ok "create table compat(run number, name varchar2(300), val varchar2(4000));
create table compat_hits(id number);
create package compat_plugin is procedure notify(p in logger.rec_logger_log); end;
/
create package body compat_plugin is
  procedure notify(p in logger.rec_logger_log) is begin insert into compat_hits values (p.id); end;
end;
/
alter trigger biu_logger_prefs disable;
update logger_prefs set pref_value = user||'.COMPAT_PLUGIN.NOTIFY' where pref_name = 'PLUGIN_FN_ERROR';
commit;
alter trigger biu_logger_prefs enable;
exec logger_configure"
  probe 1
  upgrade
  probe 2
  check 'same results as 3.1.1' ok "declare l_diff varchar2(4000); n number;
begin
  for r in (select o.name, o.val old_val, c.val new_val from compat o left join compat c on c.run = 2 and c.name = o.name
             where o.run = 1 and (c.name is null or decode(o.val, c.val, 0, 1) = 1)) loop
    l_diff := substr(l_diff||r.name||' ['||substr(r.old_val,1,150)||'] now ['||substr(r.new_val,1,150)||']; ',1,1900);
  end loop;
  if l_diff is not null then raise_application_error(-20100, l_diff); end if;
  select count(*) into n from compat where run = 1 and name not like 'column %';
  if n < 25 then raise_application_error(-20100, 'Only '||n||' results compared'); end if;
  select count(*) into n from compat_hits;
  if n <> 2 then raise_application_error(-20100, 'Plugin called '||n||' times instead of once per version'); end if;
end;
/"
  check 'failing plugin keeps the exception of the caller' ok "create procedure compat_bad(p in logger.rec_logger_log) is
begin raise_application_error(-20555,'plugin'); end;
/
exec logger.set_pref('LOGGER','PLUGIN_FN_ERROR','COMPAT_BAD')
exec logger_configure
begin
  begin
    raise_application_error(-20001,'original');
  exception when others then
    logger.log_error('failed');
    raise;
  end;
exception when others then
  if sqlcode <> -20001 or logger.last_log_status <> 'PLUGIN_FAILED' then
    raise_application_error(-20100, 'Got '||sqlcode||' '||logger.last_log_status);
  end if;
end;
/"
  check 'thousands of unfinished timers' ok "exec logger.set_level('ERROR')
begin for i in 1..5000 loop logger.time_start('t'||i); end loop; end;
/
exec logger.set_level('DEBUG')
begin
  logger.time_start('last');
  if logger.last_log_status <> 'STORED' then raise_application_error(-20100, logger.last_log_status); end if;
end;
/"

  # A session with uncommitted work stops the uninstall halfway. It must be repeatable.
  # SQLcl buffers piped input until EOF. Give both clients a complete startup
  # script over a separate pipe and keep stdin open only to hold the session.
  # SQL*Plus needs the .sql suffix. No credentials go into a file or argv.
  mkfifo "$tmp/lock"
  ln -s /dev/fd/4 "$tmp/lock.sql"
  "$SQL_CLI" -s /nolog @"$tmp/lock.sql" 4< <(
    sql_login "$UPGRADE_CONNECT"
    echo 'lock table logger_prefs in row exclusive mode;'
  ) <"$tmp/lock" >"$tmp/locker" 2>&1 &
  locker=$!
  exec 3>"$tmp/lock"
  local locked=
  for _ in {1..30}; do
    if sql_client "$UPGRADE_CONNECT" <<<'lock table logger_prefs in exclusive mode nowait;' | grep -q 'ORA-00054'; then
      locked=1; break
    fi
    sleep 1
  done
  [[ -n $locked ]] || { cat "$tmp/locker"; echo 'Could not lock LOGGER_PREFS'; exit 1; }
  check 'uninstall stops at a locked table' 'ORA-00054' '@uninstall_logger.sql'
  exec 3>&-
  wait "$locker"
  locker=
  check 'repeated uninstall' ok "@uninstall_logger.sql
drop table compat purge;
drop table compat_hits purge;
drop package compat_plugin;
drop procedure compat_bad;"
  check_removed
}

# Everyday work with a partitioned log table. $1 is the expected result of dropping a partition.
use_partitions() {
  check "$2" ok "declare
  n number;
  -- 3.1.1 has no function that returns the ID.
  function stored(p_text varchar2) return boolean is
    l_before number;
    l_after number;
  begin
    select count(*) into l_before from logger_logs where text = p_text;
    logger.log(p_text, 'compat');
    select count(*) into l_after from logger_logs where text = p_text;
    return l_after = l_before + 1;
  end;
  procedure drop_partition(p_day varchar2, p_suffix varchar2) is
    l_code number := 0;
  begin
    begin
      execute immediate 'alter table logger_logs drop partition for (timestamp '''||p_day||''')'||p_suffix;
    exception when others then l_code := sqlcode;
    end;
    if l_code <> $1 then raise_application_error(-20100,'Drop partition: '||l_code); end if;
  end;
  function unusable return number is
    l_count number;
  begin
    select (select count(*) from user_indexes where status = 'UNUSABLE')
         + (select count(*) from user_ind_partitions where status = 'UNUSABLE')
         + (select count(*) from user_ind_subpartitions where status = 'UNUSABLE') into l_count from dual;
    return l_count;
  end;
begin
  if not stored('new row') then raise_application_error(-20100,'Row not stored'); end if;
  insert into logger_logs(id,logger_level,text,time_stamp) values (-1,16,'old',timestamp '2024-05-05 23:30:00');
  insert into logger_logs(id,logger_level,text,time_stamp) values (-2,2,'old error',timestamp '2024-05-05 12:00:00');
  insert into logger_logs(id,logger_level,text,time_stamp) values (-3,16,'old',timestamp '2024-06-06 12:00:00');
  commit;
  drop_partition('2024-06-06 12:00:00',' update indexes');
  if unusable > 0 then raise_application_error(-20100,'Unusable index after update indexes'); end if;
  logger.purge;
  select count(*) + sum(case when id = -2 then 0 else 1 end) into n from logger_logs where id < 0;
  if nvl(n,0) <> 1 then raise_application_error(-20100,'Purge must keep the error only'); end if;

  insert into logger_logs(id,logger_level,text,time_stamp) values (-4,16,'old',timestamp '2024-07-07 12:00:00');
  commit;
  drop_partition('2024-07-07 12:00:00','');
  -- Only a global primary key becomes unusable, as with every Oracle table.
  if unusable > 0 then
    if '$variant' <> 'no_fk' then raise_application_error(-20100,'Unusable index after partition drop'); end if;
    execute immediate 'alter index logger_logs_pk rebuild';
  end if;
  if not stored('after drop') then raise_application_error(-20100,'Row not stored after drop'); end if;
  delete from logger_logs where id < 0;
  commit;
end;
/"
}

run_partitioned() {
  local expected=-2266 no_fk='alter table logger_logs_apex_items drop constraint logger_logs_apx_itms_fk;'
  local interval="alter table logger_logs modify partition by range (time_stamp) interval (numtodsinterval(1,'DAY'))"
  local first="(partition p0 values less than (timestamp '2020-01-01 00:00:00'));" ddl
  case $variant in
    interval) ddl="$interval $first" ;;
    subpartition) ddl="$interval subpartition by hash (id) subpartitions 4 $first" ;;
    local_pk) expected=0 ddl="$no_fk
$interval $first
alter table logger_logs drop constraint logger_logs_pk;
alter table logger_logs add constraint logger_logs_pk primary key (id, time_stamp) using index local;" ;;
    no_fk) expected=0 ddl="$no_fk
$interval $first" ;;
  esac
  install_311
  check 'partition the log table' ok "$ddl
drop index logger_logs_idx1;
create index logger_logs_idx1 on logger_logs(time_stamp, logger_level) local;"
  use_partitions "$expected" 'use under 3.1.1'
  upgrade
  use_partitions "$expected" 'same use after the upgrade'
  if [[ $variant == no_fk ]]; then
    check 'an unusable index is reported, not raised' ok "alter index logger_logs_pk unusable;
begin
  logger.log('no index');
  if logger.last_log_status <> 'INSERT_FAILED' or logger.last_log_error_code <> -1502 then
    raise_application_error(-20100, logger.last_log_status||' '||logger.last_log_error_code);
  end if;
end;
/
alter index logger_logs_pk rebuild;"
  fi
  check 'new indexes are local, UTC conversion moves rows' ok "declare l_part varchar2(3);
begin
  select partitioned into l_part from user_indexes where index_name = 'LOGGER_LOGS_REF_ID_IDX';
  if l_part <> 'YES' then raise_application_error(-20100,'REF_ID index is global'); end if;
end;
/
insert into logger_logs(id,logger_level,text,time_stamp) values (-9,2,'utc',timestamp '2024-05-05 00:30:00');
commit;
alter table logger_logs enable row movement;
@scripts/migrate_logger_logs_utc.sql Europe/Berlin 0 APPLY
declare l_time timestamp;
begin
  select time_stamp into l_time from logger_logs where id = -9;
  if l_time <> timestamp '2024-05-04 22:30:00' then raise_application_error(-20100,'Converted to '||l_time); end if;
end;
/
rollback;"
  check 'uninstall' ok '@uninstall_logger.sql'
  check_removed
}

for variant; do
  case $variant in
    plain) run_plain ;;
    interval|subpartition|local_pk|no_fk) run_partitioned ;;
    *) echo "Unknown variant $variant" >&2; exit 2 ;;
  esac
done
echo "Upgrade compatibility checks passed: $*"

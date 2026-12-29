-- Initial table script built from 1.4.0
declare
  l_count pls_integer;
  l_nullable user_tab_columns.nullable%type;

  type typ_required_columns is table of varchar2(30) index by pls_integer;
  l_required_columns typ_required_columns;


  type typ_tab_col is record (
    column_name varchar2(30),
    data_type varchar2(100));
  type typ_arr_tab_col is table of typ_tab_col index by pls_integer;

  l_new_col typ_tab_col;
  l_new_cols typ_arr_tab_col;

begin
  -- Create Table
  select count(1)
  into l_count
  from user_tables
  where table_name = 'LOGGER_LOGS';

  if l_count = 0 then
    -- Larger EXTRA values leave the row. Without CACHE every such call waits
    -- for a direct write. Existing tables keep their storage settings.
    execute immediate '
create table logger_logs(
  id number,
  logger_level number,
  text varchar2(4000),
  time_stamp timestamp,
  scope varchar2(1000),
  module varchar2(100),
  action varchar2(100),
  user_name varchar2(255),
  client_identifier varchar2(255),
  call_stack varchar2(4000),
  unit_name varchar2(255),
  line_no varchar2(100),
  scn number,
  extra clob,
  constraint logger_logs_pk primary key (id) enable,
  constraint logger_logs_lvl_ck check(logger_level in (1,2,4,8,16,32,64,128))
)
lob (extra) store as (cache logging)
    ';
  else
    -- Report the boundary before logger.set_level or any other install-time
    -- logging. A reinstall may already contain UTC rows. Never infer a zone.
    declare
      l_max_id number;
    begin
      execute immediate 'select max(id) from logger_logs' into l_max_id;
      dbms_output.put_line('LOGGER_LOGS max ID before install: ' || nvl(to_char(l_max_id), 'EMPTY'));
    end;

    -- Keep legacy SCNs readable. New Logger writes omit this column.
    select max(nullable) into l_nullable
    from user_tab_columns
    where table_name = 'LOGGER_LOGS' and column_name = 'SCN';

    if l_nullable is null then
      execute immediate 'alter table logger_logs add (scn number)';
    elsif l_nullable = 'N' then
      execute immediate 'alter table logger_logs modify (scn null)';
    end if;
  end if;

  -- 2.0.0
  l_required_columns(l_required_columns.count+1) := 'LOGGER_LEVEL';
  l_required_columns(l_required_columns.count+1) := 'TIME_STAMP';

  for i in l_required_columns.first .. l_required_columns.last loop

    select nullable
    into l_nullable
    from user_tab_columns
    where table_name = 'LOGGER_LOGS'
      and column_name = upper(l_required_columns(i));

    if l_nullable = 'Y' then
      execute immediate 'alter table logger_logs modify ' || l_required_columns(i) || ' not null';
    end if;
  end loop;

  -- Older or interrupted installs may carry an outdated level check. TIMING
  -- inserts are otherwise swallowed by ins_logger_logs and look like no logging.
  -- Keep a current constraint: adding it again validates every existing row.
  select count(1)
  into l_count
  from user_constraints
  where table_name = 'LOGGER_LOGS'
    and constraint_name = 'LOGGER_LOGS_LVL_CK'
    and constraint_type = 'C'
    and status = 'ENABLED'
    and regexp_replace(upper(search_condition_vc), '[[:space:]"]', '') = 'LOGGER_LEVELIN(1,2,4,8,16,32,64,128)';

  if l_count = 0 then
    select count(1)
    into l_count
    from user_constraints
    where table_name = 'LOGGER_LOGS'
      and constraint_name = 'LOGGER_LOGS_LVL_CK';

    if l_count > 0 then
      execute immediate 'alter table logger_logs drop constraint logger_logs_lvl_ck';
    end if;

    execute immediate 'alter table logger_logs add constraint logger_logs_lvl_ck check(logger_level in (1,2,4,8,16,32,64,128))';
  end if;

  -- 2.2.0
  -- Add additional columns
  -- Session ID of the caller.
  l_new_col.column_name := 'SID';
  l_new_col.data_type := 'NUMBER';
  l_new_cols(l_new_cols.count+1) := l_new_col;

  -- Client information from the session.
  l_new_col.column_name := 'CLIENT_INFO';
  l_new_col.data_type := 'VARCHAR2(64)'; -- taken from v$session.client_info
  l_new_cols(l_new_cols.count+1) := l_new_col;


  for i in 1 .. l_new_cols.count loop
    select count(1)
    into l_count
    from user_tab_columns
    where 1=1
      and table_name = 'LOGGER_LOGS'
      and column_name = l_new_cols(i).column_name;

    if l_count = 0 then
      execute immediate 'alter table LOGGER_LOGS add (' || l_new_cols(i).column_name || ' ' || l_new_cols(i).data_type || ')';
    end if;
  end loop;

end;
/


-- Existing rows have no reliable structured exception code.
declare
  l_count pls_integer;
begin
  select count(*) into l_count from user_tab_columns
   where table_name = 'LOGGER_LOGS' and column_name = 'ERROR_CODE';
  if l_count = 0 then
    execute immediate 'alter table logger_logs add (error_code number)';
  end if;
end;
/

-- Caller-provided correlation ID.
declare
  l_count pls_integer;
begin
  select count(1)
  into l_count
  from user_tab_columns
  where table_name = 'LOGGER_LOGS'
    and column_name = 'REF_ID';

  if l_count = 0 then
    execute immediate 'alter table logger_logs add (ref_id varchar2(255))';
  end if;
end;
/

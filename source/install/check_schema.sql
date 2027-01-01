-- Embedded in each artifact by build.sh. Inspect before the first object DDL.
-- Only the owner may operate on these names. An empty namespace is valid.
declare
  c_mode constant varchar2(12) := @LOGGER_CHECK_SCHEMA_MODE@;
  c_logs constant varchar2(30) := 'LOGGER_LOGS';
  c_items constant varchar2(30) := 'LOGGER_LOGS_APEX_ITEMS';
  c_prefs constant varchar2(30) := 'LOGGER_PREFS';
  c_clients constant varchar2(30) := 'LOGGER_PREFS_BY_CLIENT_ID';
  c_scopes constant varchar2(30) := 'LOGGER_SCOPE_LEVELS';
  n number;
  type column_set is table of boolean index by varchar2(261);
  checked_columns column_set;

  procedure reject(p_detail varchar2) is
  begin
    raise_application_error(-20041, 'Logger ' || c_mode || ' refused: ' || substrb(p_detail,1,1900));
  end;

  function present(p_table varchar2) return boolean is
    l_count number;
  begin
    select count(*) into l_count from user_tables where table_name = p_table
      and temporary = 'N' and nested = 'NO';
    return l_count = 1;
  end;

  procedure check_column(p_table varchar2, p_name varchar2, p_type varchar2,
      p_min number default null, p_nullable varchar2 default null,
      p_added boolean default false) is
    c user_tab_cols%rowtype;
  begin
    select * into c from user_tab_cols where table_name = p_table and column_name = p_name;
    checked_columns(p_table || '.' || p_name) := true;
    if c.data_type <> p_type or c.char_length < p_min
       or (p_type = 'NUMBER' and (c.data_precision < 18 or c.data_scale <> 0))
       or c.nullable <> p_nullable or c.virtual_column = 'YES' then
      reject(p_table || '.' || p_name || ' expected ' || p_type || ' ' || p_min ||
        ' nullable=' || p_nullable || ', found ' || c.data_type || ' ' || c.char_length || ' nullable=' || c.nullable);
    end if;
  exception when no_data_found then
    if not p_added or c_mode = 'VALIDATE' then reject('missing ' || p_table || '.' || p_name); end if;
  end;

  procedure check_extra_columns is
    l_default varchar2(32767);
  begin
    -- Include invisible user columns. Oracle supplies identity and virtual
    -- values itself. Reuse check_column's list, including legacy SCN.
    for c in (
      select table_name, column_name, data_default
        from user_tab_cols
       where table_name in (c_logs,c_items,c_prefs,c_clients,c_scopes)
         and user_generated = 'YES' and nullable = 'N'
         and virtual_column = 'NO' and identity_column = 'NO'
    ) loop
      if not checked_columns.exists(c.table_name || '.' || c.column_name) then
        -- DATA_DEFAULT is LONG. Inspect literals in PL/SQL without executing
        -- schema expressions or firing triggers during the preflight.
        l_default := c.data_default;
        if l_default is null
           or regexp_like(l_default, q'~^[[:space:](]*(NULL|N?'')[[:space:])]*$~', 'i') then
          reject(c.table_name || '.' || c.column_name ||
            ' is an extra NOT NULL column without a non-null default');
        end if;
      end if;
    end loop;
  end;

  procedure check_key(p_table varchar2, p_name varchar2, p_columns varchar2) is
    l_columns varchar2(4000);
  begin
    select listagg(column_name, ',') within group (order by position) into l_columns
    from user_cons_columns where table_name = p_table and constraint_name = p_name;
    -- The package never uses the key names of the log tables. 3.1.1 ran with
    -- renamed or unvalidated keys as well.
    if p_table in (c_logs,c_items) then
      select max((select listagg(cc.column_name, ',') within group (order by cc.position)
                    from user_cons_columns cc where cc.constraint_name = k.constraint_name))
        into l_columns from user_constraints k
       where k.table_name = p_table and k.constraint_type = 'P' and k.status = 'ENABLED';
      if l_columns = p_columns
         or (p_table = c_logs and l_columns in ('ID,TIME_STAMP','TIME_STAMP,ID')) then return; end if;
      reject('missing or unexpected primary key on ' || p_table || ' (' || l_columns || ')');
    end if;
    if p_table = c_prefs and c_mode <> 'VALIDATE' and l_columns is null then
      select count(*) into n from user_constraints where constraint_name = p_name
        or (table_name = p_table and constraint_type = 'P');
      if n = 0 then return; end if; -- Interrupted after dropping the legacy PK.
    end if;
    select count(*) into n from user_constraints where table_name = p_table
      and constraint_name = p_name and constraint_type = 'P'
      and status = 'ENABLED' and validated = 'VALIDATED';
    if n <> 1 or (l_columns <> p_columns and not
       (p_table = c_prefs and c_mode <> 'VALIDATE' and l_columns = 'PREF_NAME')) then
      reject('unexpected primary key ' || p_name || ' (' || l_columns || ')');
    end if;
  end;

  procedure check_rule(p_table varchar2, p_name varchar2, p_rule varchar2,
                       p_old varchar2 default null, p_required boolean default false) is
    l_rule varchar2(4000);
    l_validated user_constraints.validated%type;
  begin
    select regexp_replace(upper(search_condition_vc), '[[:space:]"]', ''), validated into l_rule, l_validated
    from user_constraints where constraint_name = p_name and table_name = p_table
      and constraint_type = 'C' and status = 'ENABLED';
    -- Reorganizing a large log table can leave its check unvalidated. An old
    -- rule is replaced, which fails after the first DDL if a row violates it.
    if l_rule is null
       or (l_validated <> 'VALIDATED' and (p_table <> c_logs or l_rule <> p_rule))
       or (l_rule <> p_rule and
       (p_old is null or c_mode = 'VALIDATE' or l_rule <> p_old)) then
      reject('unexpected definition of ' || p_name || ': ' || l_rule);
    end if;
  exception when no_data_found then
    select count(*) into n from user_constraints where constraint_name = p_name;
    if n > 0 or c_mode = 'VALIDATE' or p_required then reject('missing or incompatible ' || p_name); end if;
  end;

  procedure check_trigger(p_name varchar2, p_table varchar2) is
    l_found boolean := false;
  begin
    for t in (select table_owner,table_name,status from user_triggers where trigger_name = p_name) loop
      l_found := true;
      if t.table_owner is null or t.table_owner <> user or t.table_name is null or t.table_name <> p_table then
        reject(p_name || ' expected on ' || p_table || ', found on ' || t.table_owner || '.' || t.table_name);
      elsif c_mode = 'VALIDATE' and t.status <> 'ENABLED' then
        reject(p_name || ' on ' || p_table || ' is ' || t.status);
      end if;
    end loop;
    if c_mode = 'VALIDATE' and not l_found then reject('missing trigger ' || p_name || ' on ' || p_table); end if;
  end;

  procedure check_source(p_name varchar2, p_type varchar2, p_marker varchar2) is
  begin
    select count(*) into n from user_objects where object_name = p_name and object_type = p_type;
    if n = 0 then
      if c_mode = 'VALIDATE' then reject('missing ' || p_type || ' ' || p_name); end if;
      return;
    end if;
    select count(*) into n from user_source where name = p_name and type = p_type
      and instr(upper(text),p_marker) > 0;
    if n = 0 then reject('unrecognized ' || p_type || ' ' || p_name); end if;
  end;

  procedure check_sequence(p_name varchar2, p_table varchar2) is
    l_high number;
    l_next number;
  begin
    if c_mode = 'NOOP' then return; end if;
    if c_mode = 'INSTALL' and present(p_table) then
      execute immediate 'select max(id) from ' || p_table into l_high;
    end if;
    for s in (select * from user_sequences where sequence_name = p_name) loop
      if not present(p_table) or s.increment_by <= 0 or s.cycle_flag <> 'N' or s.min_value < 1 then
        reject('unrecognized or incompatible sequence ' || p_name);
      end if;
      -- Other objects may take IDs from the sequence. Dropping it would break them.
      select count(*) into n from user_dependencies where c_mode = 'UNINSTALL' and referenced_owner = user
        and referenced_type = 'SEQUENCE' and referenced_name = p_name
        and name not in ('LOGGER','BIU_LOGGER_APEX_ITEMS','BI_LOGGER_LOGS','BIU_LOGGER_PREFS','AIUD_LOGGER_SCOPE_LEVELS');
      if n > 0 then reject('external dependencies on ' || p_name); end if;
      -- NEXTVAL consumes one ID. LAST_NUMBER is a cache boundary.
      if c_mode = 'INSTALL' and l_high is not null then
        execute immediate 'select ' || p_name || '.nextval from dual' into l_next;
        -- On RAC every instance has its own cache, so the local value may be lower.
        -- A scalable sequence prefixes the SID, so IDs do not grow across sessions.
        if l_next <= l_high and s.scale_flag = 'N' and not (dbms_utility.is_cluster_database and s.last_number > l_high) then
          reject(p_name || ' behind ' || p_table || ' max ID ' || l_high);
        end if;
      end if;
      return;
    end loop;
    if c_mode = 'VALIDATE' or (c_mode = 'INSTALL' and l_high is not null) then
      reject('missing sequence ' || p_name || ' for ' || p_table);
    end if;
  end;

  procedure check_preferences is
    l_sql varchar2(2000);
    l_bad varchar2(1000);
  begin
    -- Only a completed regular installation requires the rows seeded by
    -- tables/logger_prefs.sql. Reinstall can still supply missing defaults.
    if c_mode = 'VALIDATE' then
      execute immediate q'~select listagg('LOGGER.' || column_value, ', ')
        within group (order by column_value)
        from table(sys.odcivarchar2list(
          'PURGE_AFTER_DAYS','PURGE_MIN_LEVEL','LOGGER_VERSION','LEVEL',
          'PROTECT_ADMIN_PROCS','INCLUDE_CALL_STACK','PREF_BY_CLIENT_ID_EXPIRE_HOURS',
          'INSTALL_SCHEMA','PLUGIN_FN_ERROR','LOGGER_DEBUG')) required
        where not exists (select 1 from logger_prefs p
          where p.pref_type = 'LOGGER' and p.pref_name = required.column_value)~' into l_bad;
      if l_bad is not null then reject('Missing preference ' || l_bad); end if;
    end if;
    -- Do not drop the preference trigger or change any row on bad input.
    select count(*) into n from user_tab_columns where table_name = c_prefs and column_name = 'PREF_TYPE';
    l_sql := q'~select min(pref_name) from logger_prefs
      where upper(pref_name) in ('PURGE_AFTER_DAYS','PURGE_AFTER_DAYS_DEBUG',
        'PURGE_AFTER_DAYS_APEX','PURGE_AFTER_DAYS_ERROR','PURGE_AFTER_DAYS_INFORMATION',
        'PURGE_AFTER_DAYS_SYS_CONTEXT','PURGE_AFTER_DAYS_TIMING','PURGE_AFTER_DAYS_WARNING',
        'PREF_BY_CLIENT_ID_EXPIRE_HOURS')
      and (trim(pref_value) is null or not regexp_like(trim(pref_value),'^[+]?[0-9]*([.,][0-9]*)?$')
           or not regexp_like(pref_value,'[1-9]'))~';
    if n = 1 then l_sql := l_sql || q'~ and nvl(upper(pref_type),'LOGGER')='LOGGER'~'; end if;
    execute immediate l_sql into l_bad;
    if l_bad is not null then reject('invalid positive value for LOGGER.' || l_bad); end if;
    -- 3.1.1 treated every other text as FALSE. 27.1.0 would protect the administration
    -- and stop after the first DDL on an invalid call stack setting.
    l_sql := q'~select max(pref_name || ' must be TRUE or FALSE, found ' || pref_value) from logger_prefs
      where upper(pref_name) in ('PROTECT_ADMIN_PROCS','INCLUDE_CALL_STACK') and pref_value collate binary not in ('TRUE','FALSE')~';
    if n = 1 then l_sql := l_sql || q'~ and nvl(upper(pref_type),'LOGGER')='LOGGER'~'; end if;
    execute immediate l_sql into l_bad;
    if l_bad is not null then reject(l_bad); end if;
    -- Same rule as logger.is_valid_plugin_fn_name. 3.1.1 also ran other names,
    -- which would now fail on every error without the application noticing.
    -- Each ASCII part starts with one letter, leaving at most 127 bytes.
    if c_mode <> 'NOOP' then
      l_sql := q'~select max(pref_value) from logger_prefs where upper(pref_name) = 'PLUGIN_FN_ERROR'
        and not regexp_like(upper(pref_value),'^[ABCDEFGHIJKLMNOPQRSTUVWXYZ][ABCDEFGHIJKLMNOPQRSTUVWXYZ0-9_$#]{0,127}(\.[ABCDEFGHIJKLMNOPQRSTUVWXYZ][ABCDEFGHIJKLMNOPQRSTUVWXYZ0-9_$#]{0,127}){0,2}$','c')~';
      if n = 1 then l_sql := l_sql || q'~ and nvl(upper(pref_type),'LOGGER')='LOGGER'~'; end if;
      execute immediate l_sql into l_bad;
      if l_bad is not null then reject('PLUGIN_FN_ERROR needs an unquoted local procedure name (max 128 bytes per part), found ' || l_bad); end if;
    end if;
  end;
begin
  if sys_context('USERENV','SESSION_USER') <> sys_context('USERENV','CURRENT_SCHEMA') then
    reject('connect directly as the installation owner');
  end if;
  for o in (select object_name,object_type from user_objects where object_type not in
    ('INDEX','TRIGGER','JOB','TABLE PARTITION','TABLE SUBPARTITION',
     'INDEX PARTITION','INDEX SUBPARTITION','LOB','PACKAGE BODY')
    and object_name in ('LOGGER','LOGGER_BUFFER','LOGGER_CONFIGURE','VALIDATE_LOGGER','LOGGER_LOGS',
      'LOGGER_LOGS_APEX_ITEMS','LOGGER_PREFS','LOGGER_PREFS_BY_CLIENT_ID','LOGGER_SCOPE_LEVELS','LOGGER_LOGS_SEQ',
      'LOGGER_APX_ITEMS_SEQ','LOGGER_LOGS_TERSE','LOGGER_LOGS_5_MIN','LOGGER_LOGS_60_MIN')) loop
    if o.object_type <> case
      when o.object_name in ('LOGGER','LOGGER_BUFFER') then 'PACKAGE'
      when o.object_name in ('LOGGER_CONFIGURE','VALIDATE_LOGGER') then 'PROCEDURE'
      when o.object_name in ('LOGGER_LOGS_SEQ','LOGGER_APX_ITEMS_SEQ') then 'SEQUENCE'
      when o.object_name in ('LOGGER_LOGS_TERSE','LOGGER_LOGS_5_MIN','LOGGER_LOGS_60_MIN') then 'VIEW'
      else 'TABLE' end then reject('unexpected ' || o.object_type || ' ' || o.object_name); end if;
  end loop;
  check_source('LOGGER','PACKAGE','G_LOGGER_VERSION');
  check_source('LOGGER','PACKAGE BODY','INS_LOGGER_LOGS');
  check_source('LOGGER_BUFFER','PACKAGE','START_CAPTURE');
  check_source('LOGGER_BUFFER','PACKAGE BODY','START_CAPTURE');
  check_source('LOGGER_CONFIGURE','PROCEDURE','BIU_LOGGER_PREFS');
  check_source('VALIDATE_LOGGER','PROCEDURE','LOGGER_CONFIGURE');
  for v in (select view_name,text_vc from user_views
    where view_name in ('LOGGER_LOGS_TERSE','LOGGER_LOGS_5_MIN','LOGGER_LOGS_60_MIN')) loop
    if v.text_vc is null or not regexp_like(v.text_vc,'FROM[[:space:]]+"?LOGGER_LOGS"?([[:space:]]|$)','i') then
      reject('unrecognized view ' || v.view_name);
    end if;
  end loop;
  check_trigger('BIU_LOGGER_PREFS',c_prefs);
  check_trigger('BIU_LOGGER_APEX_ITEMS',c_items);
  check_trigger('AIUD_LOGGER_SCOPE_LEVELS',c_scopes);
  for t in (select table_name from user_tables where table_name in (c_logs,c_prefs,c_clients,c_items,c_scopes)) loop
    if not present(t.table_name) then reject('unexpected table ' || t.table_name); end if;
  end loop;
  -- Reserve constraint names even when the intended table is still absent.
  for k in (select constraint_name,table_name from user_constraints where
       (constraint_name in ('LOGGER_LOGS_PK','LOGGER_LOGS_LVL_CK') and table_name <> c_logs)
    or (constraint_name in ('LOGGER_LOGS_APX_ITMS_PK','LOGGER_LOGS_APX_ITMS_FK') and table_name <> c_items)
    or (constraint_name in ('LOGGER_PREFS_PK','LOGGER_PREFS_CK1','LOGGER_PREFS_CK2') and table_name <> c_prefs)
    or (constraint_name in ('LOGGER_PREFS_BY_CLIENT_ID_PK','LOGGER_PREFS_BY_CLIENT_ID_CK1',
        'LOGGER_PREFS_BY_CLIENT_ID_CK2','LOGGER_PREFS_BY_CLIENT_ID_CK3') and table_name <> c_clients)
    or (constraint_name in ('LOGGER_SCOPE_LEVELS_PK','LOGGER_SCOPE_LEVELS_CK1','LOGGER_SCOPE_LEVELS_CK2')
        and table_name <> c_scopes)) loop
    reject(k.constraint_name || ' belongs to ' || k.table_name);
  end loop;
  if present(c_logs) then
    check_key(c_logs,'LOGGER_LOGS_PK','ID');
    check_column(c_logs,'ID','NUMBER');
    check_column(c_logs,'LOGGER_LEVEL','NUMBER',null,case when c_mode='VALIDATE' then 'N' end);
    check_column(c_logs,'TIME_STAMP','TIMESTAMP(6)',null,case when c_mode='VALIDATE' then 'N' end);
    check_column(c_logs,'TEXT','VARCHAR2',4000,'Y');
    check_column(c_logs,'SCOPE','VARCHAR2',1000,'Y');
    check_column(c_logs,'MODULE','VARCHAR2',100,'Y');
    check_column(c_logs,'ACTION','VARCHAR2',100,'Y');
    check_column(c_logs,'USER_NAME','VARCHAR2',255,'Y');
    check_column(c_logs,'CLIENT_IDENTIFIER','VARCHAR2',255,'Y');
    check_column(c_logs,'CALL_STACK','VARCHAR2',4000,'Y');
    check_column(c_logs,'UNIT_NAME','VARCHAR2',255,'Y');
    check_column(c_logs,'LINE_NO','VARCHAR2',100,'Y');
    check_column(c_logs,'EXTRA','CLOB',null,'Y');
    check_column(c_logs,'SCN','NUMBER',null,case when c_mode='VALIDATE' then 'Y' end,true);
    check_column(c_logs,'SID','NUMBER',null,'Y',true);
    check_column(c_logs,'CLIENT_INFO','VARCHAR2',64,'Y',true);
    check_column(c_logs,'REF_ID','VARCHAR2',255,'Y',true);
    check_column(c_logs,'ERROR_CODE','NUMBER',null,'Y',true);
    check_rule(c_logs,'LOGGER_LOGS_LVL_CK','LOGGER_LEVELIN(1,2,4,8,16,32,64,128)','LOGGER_LEVELIN(1,2,4,8,16,64,128)');
  end if;
  if present(c_items) then
    check_key(c_items,'LOGGER_LOGS_APX_ITMS_PK','ID');
    check_column(c_items,'ID','NUMBER');
    check_column(c_items,'LOG_ID','NUMBER',null,'N');
    check_column(c_items,'APP_SESSION','NUMBER',null,'N');
    check_column(c_items,'ITEM_NAME','VARCHAR2',1000,'N');
    check_column(c_items,'ITEM_VALUE','CLOB',null,'Y');
    select count(*) into n from user_constraints k join user_cons_columns c
      on c.constraint_name=k.constraint_name and c.table_name=k.table_name
      where k.table_name=c_items and k.constraint_name='LOGGER_LOGS_APX_ITMS_FK'
        and k.constraint_type='R' and k.r_owner=user
        and k.r_constraint_name in (select p.constraint_name from user_constraints p where p.table_name=c_logs)
        and k.delete_rule='CASCADE' and c.column_name='LOG_ID';
    if n = 0 then
      select count(*) into n from user_constraints where constraint_name='LOGGER_LOGS_APX_ITMS_FK';
      if n > 0 then reject('invalid LOGGER_LOGS_APX_ITMS_FK'); end if;
    end if;
    -- Oracle refuses to drop a log partition while this key is enabled. 3.1.1
    -- also works without it, but then nothing removes the related APEX items.
    select count(*) into n from user_constraints k join user_cons_columns c
      on c.constraint_name=k.constraint_name and c.table_name=k.table_name
      where k.table_name=c_items and k.constraint_type='R' and k.status='ENABLED' and k.r_owner=user
        and k.r_constraint_name in (select p.constraint_name from user_constraints p where p.table_name=c_logs)
        and k.delete_rule='CASCADE' and c.column_name='LOG_ID';
    if n = 0 and c_mode <> 'UNINSTALL' then
      dbms_output.put_line('Note: LOGGER_LOGS_APX_ITMS_FK is missing or disabled. ' ||
        'Deleting logs leaves their rows in LOGGER_LOGS_APEX_ITEMS.');
    end if;
  end if;
  if present(c_prefs) then
    check_key(c_prefs,'LOGGER_PREFS_PK','PREF_TYPE,PREF_NAME');
    check_column(c_prefs,'PREF_NAME','VARCHAR2',255);
    check_column(c_prefs,'PREF_VALUE','VARCHAR2',255,'N');
    check_column(c_prefs,'PREF_TYPE','VARCHAR2',30,null,true);
    check_column(c_prefs,'SCOPE_REVISION','NUMBER',null,'N',true);
    check_column(c_prefs,'HISTORY_SIZE','NUMBER',null,'N',true);
    check_rule(c_prefs,'LOGGER_PREFS_CK1','PREF_NAME=UPPER(PREF_NAME)');
    check_rule(c_prefs,'LOGGER_PREFS_CK2','PREF_TYPE=UPPER(PREF_TYPE)');
    if c_mode <> 'UNINSTALL' then check_preferences; end if;
  end if;
  if present(c_clients) then
    check_key(c_clients,'LOGGER_PREFS_BY_CLIENT_ID_PK','CLIENT_ID');
    check_column(c_clients,'CLIENT_ID','VARCHAR2',64);
    check_column(c_clients,'LOGGER_LEVEL','VARCHAR2',20,'N');
    check_column(c_clients,'INCLUDE_CALL_STACK','VARCHAR2',5,'N');
    check_column(c_clients,'EXPIRY_DATE','DATE',null,'N');
    check_column(c_clients,'CREATED_DATE','DATE',null,'N');
    check_rule(c_clients,'LOGGER_PREFS_BY_CLIENT_ID_CK1',
      q'~LOGGER_LEVELIN('OFF','PERMANENT','ERROR','WARNING','INFORMATION','DEBUG','TIMING','APEX','SYS_CONTEXT')~',
      q'~LOGGER_LEVELIN('OFF','PERMANENT','ERROR','WARNING','INFORMATION','DEBUG','TIMING')~');
    check_rule(c_clients,'LOGGER_PREFS_BY_CLIENT_ID_CK2','EXPIRY_DATE>=CREATED_DATE',null,true);
    check_rule(c_clients,'LOGGER_PREFS_BY_CLIENT_ID_CK3',q'~INCLUDE_CALL_STACKIN('TRUE','FALSE')~',null,true);
  end if;
  if present(c_scopes) then
    check_key(c_scopes,'LOGGER_SCOPE_LEVELS_PK','SCOPE');
    check_column(c_scopes,'SCOPE','VARCHAR2',1000,'N');
    -- A wider column could hold rules that are longer than any logged scope.
    select max(data_length) into n from user_tab_cols where table_name=c_scopes and column_name='SCOPE';
    if n > 1000 and c_mode <> 'UNINSTALL' then reject('LOGGER_SCOPE_LEVELS.SCOPE exceeds 1000 bytes'); end if;
    check_column(c_scopes,'LOGGER_LEVEL','VARCHAR2',20,'N');
    check_column(c_scopes,'EXPIRES_UTC','DATE',null,'Y');
    check_rule(c_scopes,'LOGGER_SCOPE_LEVELS_CK1',
      q'~LOGGER_LEVELIN('OFF','PERMANENT','ERROR','WARNING','INFORMATION','DEBUG','TIMING')~',null,true);
    check_rule(c_scopes,'LOGGER_SCOPE_LEVELS_CK2','SCOPE=LOWER(SCOPE)',null,true);
  end if;
  if c_mode <> 'UNINSTALL' then check_extra_columns; end if;
  if c_mode = 'UNINSTALL' then
    for fk in (select f.owner,f.constraint_name from all_constraints f join user_constraints k
      on f.r_owner=user and f.r_constraint_name=k.constraint_name
      where f.constraint_type='R' and k.table_name in (c_logs,c_items,c_prefs,c_clients,c_scopes)
        -- The script drops this table first, so its own keys cannot interfere.
        and not (f.owner=user and f.table_name=c_items)) loop
      reject('dependent foreign key ' || fk.owner || '.' || fk.constraint_name);
    end loop;
  end if;
  -- Installation keeps existing jobs as they are. Only removal drops them.
  if c_mode = 'UNINSTALL' then
    for j in (select job_name,job_type,job_action,program_name from user_scheduler_jobs
      where job_name in ('LOGGER_PURGE_JOB','LOGGER_UNSET_PREFS_BY_CLIENT')) loop
      if j.program_name is not null or nvl(j.job_type,'?') <> 'PLSQL_BLOCK' or j.job_action is null
         -- Accept the own prefix, arguments and a commit, but no other call.
         or not regexp_like(regexp_replace(upper(j.job_action),'[[:space:]"]',''),
           '^BEGIN(' || replace(upper(user),'$','\$') || '\.)?LOGGER\.' ||
           case j.job_name when 'LOGGER_PURGE_JOB' then 'PURGE' else 'UNSET_CLIENT_LEVEL' end ||
           '(\([^;]*\))?;(COMMIT;)?END;$') then
        reject('unexpected Scheduler action for ' || j.job_name);
      end if;
    end loop;
  end if;
  check_sequence('LOGGER_LOGS_SEQ',c_logs);
  check_sequence('LOGGER_APX_ITEMS_SEQ',c_items);
end;
/

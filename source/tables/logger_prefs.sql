-- New schemas start with the target key.
declare
  l_count pls_integer;
begin
  -- Create Table
  select count(1)
  into l_count
  from user_tables
  where table_name = 'LOGGER_PREFS';

  if l_count = 0 then
    execute immediate '
create table logger_prefs(
  pref_name  varchar2(255),
  pref_value  varchar2(255) not null,
  pref_type  varchar2(30) not null,
  constraint logger_prefs_pk primary key (pref_type, pref_name) enable
)
    ';
  end if;

end;
/

-- Drop trigger before DML so install/upgrade writes are not blocked; recreated after the actual LOGGER package
begin
  execute immediate 'drop trigger biu_logger_prefs';
exception
  when others then
    if sqlcode != -4080 then raise; end if; -- ORA-04080: trigger does not exist
end;
/

-- Ensure pref_type column exists before the merge so the ON clause can filter by it.
-- Backfill legacy rows so the merge can match on (pref_type, pref_name).
declare
  l_count pls_integer;
begin
  select count(1)
  into l_count
  from user_tab_columns
  where upper(table_name) = 'LOGGER_PREFS'
    and column_name = 'PREF_TYPE';

  if l_count = 0 then
    execute immediate 'alter table logger_prefs add (pref_type varchar2(30))';
  end if;

  execute immediate q'!update logger_prefs set pref_type = 'LOGGER' where pref_type is null!';
end;
/

-- A previous run may have added PREF_TYPE without enforcing NOT NULL.
declare
  l_nullable user_tab_columns.nullable%type;
begin
  select nullable into l_nullable
    from user_tab_columns
   where table_name = 'LOGGER_PREFS' and column_name = 'PREF_TYPE';
  if l_nullable = 'Y' then
    execute immediate 'alter table logger_prefs modify pref_type not null';
  end if;
end;
/

-- Used on the LEVEL row only. 0 means no scope rules and no automatic history.
declare
  l_count pls_integer;
begin
  select count(1) into l_count from user_tab_columns
   where table_name = 'LOGGER_PREFS' and column_name = 'SCOPE_REVISION';
  if l_count = 0 then
    execute immediate 'alter table logger_prefs add (scope_revision number default 0 not null)';
  end if;
  select count(1) into l_count from user_tab_columns
   where table_name = 'LOGGER_PREFS' and column_name = 'HISTORY_SIZE';
  if l_count = 0 then
    execute immediate 'alter table logger_prefs add (history_size number default 0 not null)';
  end if;
end;
/

-- DDL commits independently. Drop only the known single-column key.
-- A retry after DROP sees no key and proceeds directly to ADD.
declare
  l_columns varchar2(4000);
begin
  select listagg(c.column_name, ',') within group (order by c.position)
    into l_columns
    from user_constraints k
    join user_cons_columns c
      on c.table_name = k.table_name and c.constraint_name = k.constraint_name
   where k.table_name = 'LOGGER_PREFS'
     and k.constraint_name = 'LOGGER_PREFS_PK'
     and k.constraint_type = 'P';

  if l_columns = 'PREF_NAME' then
    execute immediate 'alter table logger_prefs drop constraint logger_prefs_pk';
  elsif l_columns = 'PREF_TYPE,PREF_NAME' then
    return;
  elsif l_columns is not null then
    raise_application_error(-20001, 'Unexpected LOGGER_PREFS_PK columns: ' || l_columns);
  end if;
  execute immediate 'alter table logger_prefs add constraint logger_prefs_pk primary key (pref_type, pref_name)';
end;
/

-- Ensure that pref_name is upper
declare
  type typ_constraint is record(
    name user_constraints.constraint_name%type,
    condition varchar(500)
  );

  type typ_tab_constraint is table of typ_constraint index by pls_integer;

  l_constraint typ_constraint;
  l_constraints typ_tab_constraint;
  l_count pls_integer;
  l_sql varchar2(500);
begin
  l_constraint.name := 'LOGGER_PREFS_CK1';
  l_constraint.condition := 'check (pref_name = upper(pref_name))';
  l_constraints(l_constraints.count+1) := l_constraint;

  l_constraint.name := 'LOGGER_PREFS_CK2';
  l_constraint.condition := 'check (pref_type = upper(pref_type))';
  l_constraints(l_constraints.count+1) := l_constraint;

  -- All pref names/types should be upper
  update logger_prefs
  set
    pref_name = upper(pref_name),
    pref_type = upper(pref_type)
  where pref_name != upper(pref_name)
     or pref_type != upper(pref_type);

  for i in l_constraints.first .. l_constraints.last loop
    select count(1)
    into l_count
    from user_constraints
    where 1=1
      and table_name = 'LOGGER_PREFS'
      and constraint_name = l_constraints(i).name;

    if l_count = 0 then
      l_sql := 'alter table logger_prefs add constraint %CONSTRAINT_NAME% %CONSTRAINT_CONDITION%';
      l_sql := replace(l_sql, '%CONSTRAINT_NAME%', l_constraints(i).name);
      l_sql := replace(l_sql, '%CONSTRAINT_CONDITION%', l_constraints(i).condition);

      execute immediate l_sql;
    end if;
  end loop; -- l_constraints

end;
/

declare
begin
  $if $$logger_no_op_install $then
    null;
  $else
    -- Configure Data
    merge into logger_prefs p
    using (
      select 'PURGE_AFTER_DAYS' pref_name, '7' pref_value from dual union
      select 'PURGE_MIN_LEVEL' pref_name, 'DEBUG' pref_value from dual union
      select 'LOGGER_VERSION' pref_name, 'x.x.x' pref_value from dual union -- x.x.x will be replaced when running the build script
      select 'LEVEL' pref_name, 'DEBUG' pref_value from dual union
      select 'PROTECT_ADMIN_PROCS' pref_name, 'TRUE' pref_value from dual union
      select 'INCLUDE_CALL_STACK' pref_name, 'TRUE' pref_value from dual union
      select 'PREF_BY_CLIENT_ID_EXPIRE_HOURS' pref_name, '12' pref_value from dual union
      select 'INSTALL_SCHEMA' pref_name, sys_context('USERENV','CURRENT_SCHEMA') pref_value from dual union
      -- Leave the error plugin disabled until configured.
      select 'PLUGIN_FN_ERROR' pref_name, 'NONE' pref_value from dual union
      -- Internal debugging is separate from the DEBUG log level.
      select 'LOGGER_DEBUG' pref_name, 'FALSE' pref_value from dual
      ) d
      on (p.pref_type = 'LOGGER' and p.pref_name = d.pref_name)
    when matched then
      update set p.pref_value =
        case
          -- Only LOGGER_VERSION should be updated during an update
          when p.pref_name = 'LOGGER_VERSION' then d.pref_value
          else p.pref_value
        end
    when not matched then
      insert (p.pref_type, p.pref_name, p.pref_value)
      values ('LOGGER', d.pref_name, d.pref_value);
  $end
end;
/

-- Normalize numeric preferences to integer (ceiling) for existing rows.
declare
  l_normalized logger_prefs.pref_value%type;
  function is_numeric_logger_pref_name(p_pref_name in logger_prefs.pref_name%type)
    return boolean
  as
    -- Historical snapshot: keep this list limited to the numeric preferences that
    -- existed when the migration was introduced; future prefs do not belong here.
    gc_numeric_pref_names constant sys.odcivarchar2list := sys.odcivarchar2list(
      'PREF_BY_CLIENT_ID_EXPIRE_HOURS',
      'PURGE_AFTER_DAYS',
      'PURGE_AFTER_DAYS_APEX',
      'PURGE_AFTER_DAYS_DEBUG',
      'PURGE_AFTER_DAYS_ERROR',
      'PURGE_AFTER_DAYS_INFORMATION',
      'PURGE_AFTER_DAYS_SYS_CONTEXT',
      'PURGE_AFTER_DAYS_TIMING',
      'PURGE_AFTER_DAYS_WARNING'
    );
  begin
    for i in 1 .. gc_numeric_pref_names.count loop
      if p_pref_name = gc_numeric_pref_names(i) then
        return true;
      end if;
    end loop;

    return false;
  end is_numeric_logger_pref_name;

  function normalize_legacy_integer_pref(p_name varchar2, p_str varchar2)
    return varchar2
  as
    -- Legacy installs accepted a looser numeric syntax than logger.set_pref.
    -- Round positive legacy fractions up. Zero, negative and unreadable
    -- values stop the upgrade rather than silently shortening retention.
    l_value varchar2(255) := trim(p_str);
    l_integer_part varchar2(255);
    l_fraction_part varchar2(255);
    l_num number;
  begin
    if l_value is null or not regexp_like(l_value, '[1-9]') then
      raise_application_error(-20000, 'Invalid positive value for LOGGER.' || p_name);
    end if;

    if substr(l_value, 1, 1) in ('.', ',') then
      l_value := '0' || l_value;
    elsif substr(l_value, 1, 2) in ('+.', '+,') then
      l_value := substr(l_value, 1, 1) || '0' || substr(l_value, 2);
    end if;

    if substr(l_value, -1) in ('.', ',') then
      l_value := l_value || '0';
    end if;

    if not regexp_like(l_value, '^[+]?[0-9]+([.,][0-9]+)?$') then
      raise_application_error(-20000, 'Invalid positive value for LOGGER.' || p_name);
    end if;

    l_integer_part := regexp_substr(l_value, '^[+]?[0-9]+');
    l_fraction_part := regexp_substr(l_value, '[.,]([0-9]+)$', 1, 1, null, 1);
    l_num := to_number(l_integer_part);

    if l_fraction_part is not null and regexp_like(l_fraction_part, '[1-9]') then
      l_num := l_num + 1;
    end if;

    return to_char(l_num);
  end normalize_legacy_integer_pref;
begin
  for r in (
      select rowid rid, pref_name, pref_value
        from logger_prefs
       where pref_type = 'LOGGER'
    ) loop
    continue when not is_numeric_logger_pref_name(r.pref_name);
    l_normalized := normalize_legacy_integer_pref(r.pref_name, r.pref_value);
    update logger_prefs
       set pref_value = l_normalized
     where rowid = r.rid and pref_value <> l_normalized;
  end loop;
end;
/

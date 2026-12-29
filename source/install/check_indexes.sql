-- Preflight collisions before object DDL, create only missing indexes after
-- the tables exist, and run exactly the same shape check in validate_logger.
declare
  c_mode constant varchar2(12) := @LOGGER_CHECK_INDEXES_MODE@;

  -- A partitioned index reports N/A. Its partitions carry the status.
  function usable(p_index varchar2, p_status varchar2) return boolean is
    n number;
  begin
    if p_status <> 'N/A' then return p_status = 'VALID'; end if;
    select count(*) into n from (
      select status from user_ind_partitions where index_name = p_index
      union all
      select status from user_ind_subpartitions where index_name = p_index)
     where status not in ('USABLE', 'N/A');
    return n = 0;
  end;

  -- Dropping a partition would leave a global index unusable.
  function locality(p_table varchar2) return varchar2 is
    n number;
  begin
    select count(*) into n from user_part_tables where table_name = p_table;
    return case when n > 0 then ' local' end;
  end;

  -- An index with further columns after the expected ones serves the same queries.
  procedure ensure_index(p_name varchar2, p_table varchar2, p_columns varchar2) is
    l_found boolean := false;
  begin
    for i in (
      select ix.index_name, ix.table_name, ix.status, ix.visibility, ix.index_type,
             ix.uniqueness, ix.table_owner,
             (select listagg(ic.column_name || case ic.descend when 'DESC' then ' DESC' end, ',')
                within group (order by ic.column_position)
              from user_ind_columns ic where ic.index_name = ix.index_name) cols
      from user_indexes ix
      where ix.index_name = p_name or (ix.table_owner = user and ix.table_name = p_table)
    ) loop
      if i.table_owner = user and i.table_name = p_table and instr(i.cols || ',', p_columns || ',') = 1
         and usable(i.index_name, i.status) and i.visibility = 'VISIBLE'
         and i.index_type in ('NORMAL', 'FUNCTION-BASED NORMAL') and i.uniqueness = 'NONUNIQUE' then
        l_found := true;
      elsif i.index_name = p_name or (i.table_name = p_table and i.cols = p_columns) then
        raise_application_error(-20042, p_name || ' requires a usable visible nonunique index on ' ||
          p_table || '(' || p_columns || '), found ' || i.index_name || ' on ' ||
          i.table_name || '(' || substr(i.cols,1,300) || ') ' || i.status || ' ' || i.visibility);
      end if;
    end loop;
    if not l_found then
      if c_mode = 'CREATE' then
        execute immediate 'create index ' || p_name || ' on ' || p_table || '(' || p_columns || ')' ||
          locality(p_table);
      elsif c_mode = 'VALIDATE' then
        raise_application_error(-20042, 'Missing index on ' || p_table || '(' || p_columns || ')');
      end if;
    end if;
  end;
begin
  ensure_index('LOGGER_LOGS_IDX1','LOGGER_LOGS','TIME_STAMP,LOGGER_LEVEL');
  ensure_index('LOGGER_LOGS_REF_ID_IDX','LOGGER_LOGS','REF_ID');
  ensure_index('LOGGER_APEX_ITEMS_IDX1','LOGGER_LOGS_APEX_ITEMS','LOG_ID');
end;
/

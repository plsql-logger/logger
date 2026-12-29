-- Optional DBA maintenance in the target PDB, after upgrade or uninstall.
-- Use a dedicated SQL*Plus or SQLcl session and trusted, unquoted owner names.
-- @scripts/cleanup_logger_contexts.sql LOGGER_USER
-- @scripts/cleanup_logger_contexts.sql APPLY:LOGGER_USER
-- Stop concurrent DDL. DROP CONTEXT commits and cannot be rolled back.
set serveroutput on
set verify off
set define on

declare
  l_request constant varchar2(4000) := upper(trim('&1'));
  l_apply constant boolean := substr(l_request, 1, 6) = 'APPLY:';
  l_owner varchar2(128);
  l_legacy varchar2(128);
  l_recent varchar2(128);
  l_count pls_integer;
  l_conflict boolean := false;
  l_drop_legacy boolean;
  l_drop_recent boolean := false;

  function matches_logger(p_name varchar2) return boolean is
    l_binding dba_context%rowtype;
  begin
    select * into l_binding from dba_context where namespace = p_name;
    dbms_output.put_line(p_name || ' -> ' || l_binding.schema || '.' ||
                         l_binding.package || ' (' || l_binding.type || ')');
    if l_binding.schema = l_owner and l_binding.package = 'LOGGER'
       and l_binding.type = 'ACCESSED GLOBALLY' then
      return true;
    end if;
    l_conflict := true;
    dbms_output.put_line('Binding mismatch. Leave this namespace untouched.');
    return false;
  exception when no_data_found then
    dbms_output.put_line(p_name || ' absent');
    return false;
  end;

  procedure remove_context(p_name varchar2) is
  begin
    -- Recheck immediately before the DDL. Oracle cannot drop by binding.
    if matches_logger(p_name) then
      execute immediate 'drop context ' || sys.dbms_assert.enquote_name(p_name, false);
      dbms_output.put_line('Dropped ' || p_name);
    elsif l_conflict then
      raise_application_error(-20052, 'Binding changed during cleanup');
    end if;
  end;
begin
  if l_request is null or not regexp_like(l_request, '^(APPLY:)?[ABCDEFGHIJKLMNOPQRSTUVWXYZ][ABCDEFGHIJKLMNOPQRSTUVWXYZ0-9_$#]{0,127}$', 'c') then
    raise_application_error(-20050, 'Expected OWNER for preview or APPLY:OWNER for cleanup');
  end if;
  l_owner := regexp_replace(l_request, '^APPLY:', '');
  l_legacy := substr(l_owner, 1, 23) || '_LOGCTX';
  l_recent := substrb(l_owner, 1, 121) || '_LOGCTX';
  dbms_output.put_line(case when l_apply then 'APPLY' else 'PREVIEW' end ||
    ' in ' || sys_context('USERENV', 'CON_NAME') || ' for ' || l_owner);
  l_drop_legacy := matches_logger(l_legacy);
  if l_recent <> l_legacy then
    l_drop_recent := matches_logger(l_recent);
  end if;
  if l_apply then
    if l_conflict then
      raise_application_error(-20051, 'Unexpected context binding. No contexts dropped.');
    end if;
    if l_drop_legacy or l_drop_recent then
      -- A live pre-upgrade Logger still needs its context. Require the
      -- compatibility declaration if the package is still installed.
      select count(*) into l_count from dba_objects o
       where o.owner = l_owner and o.object_name = 'LOGGER' and o.object_type = 'PACKAGE'
         and (o.status <> 'VALID' or not exists (
           select 1 from dba_source s where s.owner = o.owner and s.name = o.object_name
             and s.type = 'PACKAGE' and instr(lower(s.text), 'pragma deprecate(g_context_name,') > 0));
      if l_count > 0 then
        raise_application_error(-20053, 'Upgrade or uninstall Logger before cleanup');
      end if;
      if l_drop_legacy then remove_context(l_legacy); end if;
      if l_drop_recent then remove_context(l_recent); end if;
    end if;
  end if;
end;
/
undefine 1

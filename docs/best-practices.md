[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Best practices

* [PL/SQL procedure / function template](#plsql-procedure--function-template)
* [Logger levels guide](#logger-levels-guide)
* [Debugging a running process with client-specific levels](#debugging-a-running-process-with-client-specific-levels)

## PL/SQL procedure / function template

Run the examples in SQLcl or SQL*Plus against a disposable regular installation.
The writer needs CREATE PROCEDURE in its own schema, EXECUTE on LOGGER and
a private synonym. Local types keep the template independent of Logger table
privileges. Use synthetic data and never pass secrets to `append_param`.
[`append_sensitive_param`](logger-api.md#sensitive-inputs) records only the name. In a
connection pool, [reset the session](logger-api.md#session-reset) when a request ends.

**Writer**

```sql
create or replace package pkg_example as
  procedure process_order(p_order_id number);
end pkg_example;
/
create or replace package body pkg_example as
  procedure process_order(p_order_id number) is
    l_scope constant varchar2(1000) := lower($$plsql_unit) || '.process_order';
    l_params logger.tab_param;
  begin
    logger.append_param(l_params, 'p_order_id', p_order_id);
    logger.log('START', l_scope, null, l_params);
    if p_order_id is null then
      raise_application_error(-20003, 'Order ID required');
    end if;
    logger.log('END', l_scope);
  exception
    when others then
      logger.log_error('Order processing failed', l_scope, null, l_params);
      raise;
  end process_order;
end pkg_example;
/
exec pkg_example.process_order(42)
```

## Logger levels guide
This guide recommends when to use each level. The shares are rough expectations
for a typical application.

### Summary

| Level | Actionable | Target audience | Approximate share |
| :--- | :--- | :--- | :--- |
| Debug | No | Developers | 90% |
| Information | No | Developers/Business | 1% |
| Warning | Yes | Developers/Business | 1% |
| Error | Yes | Developers/IT/DBA | 5% |
| Permanent | No | Developers/Business | 0.5% |

*Actionable* means issues that require follow up by a business unit.

### Debug
Use `logger.log` for everything that helps developers and needs no follow-up.
By default Logger deletes debug entries after seven days, so log as much as you
need. It never deletes ERROR, WARNING and INFORMATION entries [by default](logger-api.md#purge).
Use those levels more sparingly.

### Information
Use `logger.log_info` or `logger.log_information` for messages that you want to
keep longer than debug entries but that need no follow-up. For a long-running
process these can be:

* start and end
* major steps
* number of rows processed

### Warning
Use `logger.log_warn` or `logger.log_warning` for problems that are not critical but
need follow-up. An example is a missing optional setting. Name the setting and the
default value used instead. For a critical problem raise an error and call
`logger.log_error`.

### Error
Call [`logger.log_error`](logger-api.md#log_error) inside the exception
handler to capture the active error. Level and scope filters still apply.
For an accepted error Logger collects stack information even when
INCLUDE_CALL_STACK is FALSE. The combined stack can be truncated at 4,000 bytes.

### Permanent
Use `logger.log_permanent` for messages that must never be purged. `logger.purge` and
`logger.purge_all` keep them regardless of `PURGE_MIN_LEVEL`. Only an explicit delete
from `logger_logs` removes them. For example, log the new version number at the end of
each application upgrade.

## Debugging a running process with client-specific levels

In production the global level typically stays at `ERROR`, so `logger.log` calls are
suppressed. A client override turns on debug output for a single session or job,
even while it is running, and leaves the global level alone. See
[`SET_LEVEL`](logger-api.md#set_level) for the full reference.

This example owns the identifier for the duration of a standalone batch.
It restores the previous identifier on success and failure. Use a unique
identifier if only one job should receive the override.

**Writer**

```sql
create or replace procedure run_long_batch(
  p_client_id in varchar2,
  p_iterations in pls_integer)
as
  l_previous varchar2(64) := sys_context('USERENV', 'CLIENT_IDENTIFIER');
  l_scope constant varchar2(1000) := 'run_long_batch';
  l_params logger.tab_param;
  procedure restore_identifier is
  begin
    if l_previous is null then
      dbms_session.clear_identifier;
    else
      dbms_session.set_identifier(l_previous);
    end if;
  end;
begin
  logger.append_param(l_params, 'p_client_id', p_client_id);
  logger.append_param(l_params, 'p_iterations', p_iterations);

  -- Tag this session so a client-specific level can target it
  dbms_session.set_identifier(p_client_id);

  logger.log('START', l_scope, null, l_params);

  for i in 1..p_iterations loop
    logger.log('i: ' || i, l_scope);
    -- ... process one unit of work ...
  end loop;

  logger.log('END', l_scope);
  restore_identifier;
exception
  when others then
    restore_identifier;
    raise;
end run_long_batch;
/
```

Enable the override as the installation owner before the test run or while a longer job is running.

**Owner**

```sql
exec logger.set_level(logger.g_debug_name, 'nightly_import');
```

Run the batch in the writer session.

**Writer**

```sql
exec run_long_batch('nightly_import', 3)
```

All sessions using this identifier share the override. Remove it as the owner after the test.

**Owner**

```sql
exec logger.unset_client_level('nightly_import');
```

Client overrides expire after 12 hours by default
(`PREF_BY_CLIENT_ID_EXPIRE_HOURS`). [Schedule cleanup](operations.md#maintenance)
to remove inactive rows. Clear sensitive overrides explicitly when debugging ends.

In APEX, check `sys_context('USERENV', 'CLIENT_IDENTIFIER')` in the target session before choosing the override key.

---

[← Documentation](README.md) · [Back to top](#best-practices) · [Logger API →](logger-api.md)

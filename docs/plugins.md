[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Plugins

[About](#about) · [Configuration](#configuration) · [Interface](#plugin-interface) · [Example](#example) · [Recursion](#recursion) · [Failures](#errors-in-plugin) · [Cleanup](#remove-the-example-plugin)

## About
A plugin runs your own code after Logger has stored a log row, for example to
send a notification after an error. Conditional compilation keeps the call out of
the package until a plugin is configured.

### Plugin procedures

Logger supports one plugin type.

| Name | Associated procedure | Description |
| :--- | :--- | :--- |
| `PLUGIN_FN_ERROR` | `logger.log_error` | Receives the stored error row as a record. Runs only after Logger stored the row successfully. |

## Configuration
Run the [complete example](#example) as the installation owner in a
disposable regular installation with ERROR enabled and no existing plugin.
Use SQLcl or SQL*Plus. Registration changes the global error handler.
Only the installation owner may set `PLUGIN_FN_ERROR` or run
`logger_configure`, even when `PROTECT_ADMIN_PROCS` is FALSE. Logger
invokes the selected procedure with the installation owner's privileges.

Accepted values are `NONE`, a standalone procedure name, `package.procedure`
or `schema.package.procedure`.
Use unquoted ASCII identifiers. Each part must start with a letter and
may contain letters, digits, `_`, `$` and `#`. Logger checks a maximum of
128 bytes per part at runtime. The entire name, including dots, must also
fit in `LOGGER_PREFS.PREF_VALUE` (`VARCHAR2(255)`).

Commit the preference and call `logger_configure` to refresh the compile
flags. When plugin support is already compiled in, the runtime checks
the configured procedure name and skips dispatch for `NONE`. Selection
sees the caller's pending preference. A rollback restores the previous
selection. It cannot undo work already committed by a callback. Commit
configuration changes before sending errors to an external service.

## Plugin interface
A plugin is a standalone procedure or a procedure in a package with this signature.

```text
procedure <name_of_procedure>(
  p_rec in logger.rec_logger_log)
```

The callback receives the values from the committed insert, including
the UTC timestamp, normalized scope and complete `extra` CLOB. When the
message exceeds 4000 **bytes**, `p_rec.text` contains
`Text moved to EXTRA column`. Read `p_rec.extra` for the full message.
Existing extra content and parameters precede the moved text. No query
against a log view is needed. Use the callback argument directly.
The 3.1.1 accessor `logger.get_plugin_rec` is deprecated and reads
session state that a later error or session reset can replace.

See [Types](logger-api.md#types) for the fields of `logger.rec_logger_log`.

## Example

This example creates, registers and runs a plugin.

### Plugin procedure
Create the procedure that Logger calls for each error.

**Plugin owner**

```sql
create or replace procedure log_test_plugin(
  p_rec in logger.rec_logger_log)
as
begin
  dbms_output.put_line('In Plugin');
  dbms_output.put_line('p_rec.id: ' || p_rec.id);

  dbms_output.put_line('Text: ' || p_rec.text);

end;
/
```

### Register and configure

**Plugin owner**

```sql
exec logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'log_test_plugin');
commit;
exec logger_configure;
```

### Run

**Plugin owner**

```sql
set serveroutput on
exec logger.log_error('hello')
```

Expect `In Plugin`, the generated ID and `Text: hello`.

## Other
### Recursion
An error plugin does not call itself. If its code calls `logger.log_error`, Logger
stores the second error row but does not run the plugin again. This prevents
infinite loops.

**Plugin owner**

```sql
create or replace procedure log_test_plugin(p_rec in logger.rec_logger_log) as
begin
  dbms_output.put_line('In Plugin');
  logger.log_error('will not trigger plugin');
end;
/
exec logger.log_error('regular log_error call')
```

Expect one `In Plugin` line and two error rows.

Inside the plugin, `p_rec` continues to describe the original error
even when the callback logs another error. A nested
`logger.log_error` function call returns the ID of its own row and makes
it available through `logger.last_log_id`. When the plugin returns, the outer
`logger.log_error` function returns the original error ID. Logger also
restores that ID in `logger.last_log_id` on both success and failure.

### Errors in plugin

The callback is synchronous and runs in its own autonomous transaction.
Successful return commits its changes. An exception rolls back pending work.
A plugin cannot see uncommitted caller data. Avoid touching rows locked by
the caller. Explicit commits and external effects such as notifications can
survive even if the plugin subsequently fails.

By default the caller receives the committed log ID and no exception. Logger stores a
second ERROR entry `Exception in plugin procedure: <name>` with the scope of the original
entry, whose ID is in EXTRA as `Logger.id`. The plugin is not called for it. Watch for these
entries, or check `logger.last_log_status = 'PLUGIN_FAILED'` and `logger.last_log_error_code`
immediately after the call.
The callback receives the application error code in `p_rec.error_code`.

If the application depends on plugin exceptions, opt in per session.
The main log remains committed even in strict mode. Reset this setting before
returning a pooled connection.

**Plugin owner**

```sql
begin
  logger.set_plugin_strict(true);
  logger.log_error('testing plugin error');
  logger.set_plugin_strict(false);
exception when others then
  logger.set_plugin_strict(false);
  raise;
end;
/
```

### Remove the example plugin

**Plugin owner**

```sql
exec logger.set_pref('LOGGER', 'PLUGIN_FN_ERROR', 'NONE')
commit;
exec logger_configure
drop procedure log_test_plugin;
```

---

[← Documentation](README.md) · [Back to top](#plugins) · [Logger API →](logger-api.md)

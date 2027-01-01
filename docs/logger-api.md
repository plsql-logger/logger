[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Logger API

[Messages](#main-logger-procedures) · [Parameters](#append_param) · [Levels](#logger-levels) · [Set level](#set-logging-level) · [Levels per scope](#set_scope_level) · [Timers](#timing-procedures) · [Reference ID](#reference-id) · [Scope filters](#scope-filters) · [Log buffer](#log-buffer)

[Preferences](#set_pref) · [Purge](#purge) · [Diagnostics](#logging-diagnostics) · [Session reset](#session-reset) · [Sensitive inputs](#sensitive-inputs)

## Using the examples

Run the SQL blocks as scripts in SQLcl or SQL*Plus with `set serveroutput on`.
Syntax sections describe signatures. Include the final slash when running
a PL/SQL block. For CLOB output use `set long 10000`. Use a disposable regular installation
at DEBUG with the [consumer synonyms](installation.md) in place.

- **Writer** needs EXECUTE on LOGGER. Creating the sample procedures also
  requires CREATE PROCEDURE in the writer's own schema.
- **Reader** needs READ on the log tables or views queried. Switch sessions
  after writing. IDs, times and environment details depend on your run.
- **Owner** examples change shared settings or delete data. Use a test
  schema with no other users. APEX and gateway examples have extra prerequisites.

## Constants

| Name | Description |
| :--- | :--- |
| `g_logger_version` | Installed Logger version as a string. |
| `g_logger_version_major` | Major version number as `pls_integer`. |
| `g_logger_version_minor` | Minor version number as `pls_integer`. |
| `g_logger_version_patch` | Patch version number as `pls_integer`. |
| `g_context_name` | Deprecated historical namespace (`<first 121 bytes of schema>_LOGCTX`). Its value does not imply that a context exists. |

## Compatibility and session state

Omit `p_params` for a fresh empty collection on every call. Build explicit
parameters in a local `logger.tab_param`. The deprecated 3.1.1 variable
`gc_empty_tab_param` remains writable. Passing it explicitly includes its
current contents. `reset_session` empties it.

Use `allow_scope`, `deny_scope`, `unset_scope` and `clear_scope_filters`
to manage session filters. The pattern lists are private. Read the latest
ID with `logger.last_log_id` or keep the ID returned by a logging function.

Deprecated names remain callable in 27.1.0 and can produce PLW-06020.
There is no scheduled removal. Debug-only declarations and the trigger
helper `can_update_logger_prefs` are internal. Use `set_pref` to change
preferences.

## Session reset

Call `logger.reset_session` when returning a pooled connection, including
after exceptions. It clears reference ID, filters, timers, last ID, diagnostics,
failure count, strict plugin mode, callback record, APEX exclusions and the
[log buffer](#log-buffer).
It leaves the transaction, CLIENT_IDENTIFIER and stored preferences intact.
The pool must manage the identifier. An active error plugin cannot reset Logger.

## Sensitive inputs

Use `logger.append_sensitive_param(l_params, 'credential')` to append the
label and `[REDACTED]`. Never pass the value. Logger does not scrub arbitrary
text, extras or ordinary parameters. Both CGI helpers omit standard cookie
and authorization headers, HTTP_X_API_KEY and HTTP_X_AUTH_TOKEN. Review
custom headers and query strings before collecting the environment.

## Logging diagnostics

The following functions read the current database session. Read them before
the next logging call. Package reinitialization clears this state.

| Function | Result |
| --- | --- |
| `last_log_id` | Read immediately after logging. `set_level` also writes an entry and replaces the ID and status. Skipped calls and failed main inserts clear the ID. A plugin or snapshot failure retains the committed ID. Inside a plugin, nested calls expose their own IDs. When the plugin exits, Logger restores the outer error ID. |
| `last_log_status` | Initially null. SKIPPED for a filtered, disabled or intentionally unwritten call. STORED for a committed row. LOG_FAILED for internal processing, INSERT_FAILED for persistence, PLUGIN_FAILED for a callback and SNAPSHOT_FAILED for APEX post-processing. |
| `last_log_error_code` | Internal SQLCODE for the latest failed attempt, otherwise null. |
| `log_failure_count` | Cumulative failures, including failed nested calls. Skips do not count. |

Internal logging failures are isolated. Administration, explicit input validation,
argument evaluation, package loading and [strict plugins](plugins.md#errors-in-plugin)
(`set_plugin_strict`) can still raise exceptions. Logger raises ORA-20000 for invalid arguments and
rejected administration, and ORA-20001 when deleting a reserved preference or
inserting or updating `LOGGER_PREFS` directly in a regular installation. Diagnostics contain no payload or exception text.

The main logging functions return the same ID as their procedure counterparts
leave in `last_log_id`. Check for null before using it as a foreign key.

**Writer**

```sql
declare
  l_id number;
begin
  logger.log('payment processed', p_scope => 'payment.process');
  l_id := logger.last_log_id;
  dbms_output.put_line('Procedure ID = ' || l_id);
  l_id := logger.log('payment confirmed', p_scope => 'payment.process');
  dbms_output.put_line('Function ID = ' || l_id);
end;
/
```

## Logger levels
The effective logging threshold admits entries whose numeric level is **less
than or equal to** that threshold. DEBUG admits ERROR and WARNING. ERROR
suppresses WARNING. OFF disables normal logging. Scope filters still apply.
The [purge minimum](#purge) uses the opposite comparison.

| API | Level input |
| --- | --- |
| `set_level` | Name or defined integer value, including integer text |
| `ok_to_log` | Numeric overload for numbers, character overload for names. Use `16` or `'DEBUG'`. The string `'16'` returns FALSE. |
| `set_pref` for LEVEL or PURGE_MIN_LEVEL | Names only, trimmed and case insensitive |
| `ins_logger_logs`, timer and helper `p_level` arguments | Positive entry levels only. OFF (0) is a filter setting. |

Passing `g_off` to `ins_logger_logs` or a `log_...` helper violates the stored-level constraint.
Check `last_log_status` for `INSERT_FAILED`. Use a positive level such as
`g_debug` for inserts and explicit timer levels.

**Note:** `SYS_CONTEXT` and `APEX` are entry-type labels, not filter thresholds. Passing either to `set_level` is deprecated and automatically maps to `DEBUG`. `TIMING` is a valid filter level and is not remapped.

TIMING (32) is therefore the highest threshold you can configure with `set_level`. Passing `g_sys_context` (64)
or `g_apex` (128) as an explicit `p_level` to `ok_to_log`, a timer or a `log_...` helper then
fails the level check and skips the entry. Omit `p_level` to store these labels. An upgrade maps
a global `SYS_CONTEXT` or `APEX` level to `DEBUG`. Client overrides that hold one of them keep it until they
expire or are replaced.

### Numeric
Use these constants for numeric arguments.

| Name | Description |
| :--- | :--- |
| `g_off` | Logger level off (0). |
| `g_permanent` | Logger level permanent (1). |
| `g_error` | Logger level error (2). |
| `g_warning` | Logger level warning (4). |
| `g_information` | Logger level information (8). |
| `g_debug` | Logger level debug (16). |
| `g_timing` | Logger level timing (32). Valid filter level; not remapped by `set_level`. |
| `g_sys_context` | System context entry type (64). Deprecated only as a filter level. |
| `g_apex` | APEX entry type (128). Deprecated only as a filter level. |

### Name
Use these constants for name arguments.

| Name | Description |
| :--- | :--- |
| `g_off_name` | Logger level name: OFF |
| `g_permanent_name` | Logger level name: PERMANENT |
| `g_error_name` | Logger level name: ERROR |
| `g_warning_name` | Logger level name: WARNING |
| `g_information_name` | Logger level name: INFORMATION |
| `g_debug_name` | Logger level name: DEBUG |
| `g_timing_name` | Logger level name: TIMING |
| `g_sys_context_name` | *Deprecated as filter level* Logger level name: SYS_CONTEXT — maps to DEBUG when passed to `set_level` |
| `g_apex_name` | *Deprecated as filter level* Logger level name: APEX — maps to DEBUG when passed to `set_level` |

## APEX item types
The `p_item_type` argument of `log_apex_items` selects the items to capture.

| Name | Description |
| :--- | :--- |
| `g_apex_item_type_all` | Eligible application and page items |
| `g_apex_item_type_app` | Eligible application items only |
| `g_apex_item_type_page` | Eligible page items only |
| `<page_number>` | Eligible page items for the specified page |

## Types

| Name | Description |
| :--- | :--- |
| `rec_param` | Record with `name` (varchar2) and `val` (varchar2) |
| `tab_param` | Array of `rec_param` |
| `rec_logger_log` | Plugin procedure input with fields `id`, `logger_level`, `text`, `time_stamp`, `scope`, `module`, `action`, `user_name`, `client_identifier`, `call_stack`, `unit_name`, `line_no`, `extra`, `sid`, `client_info`, `ref_id` and `error_code`. See [Plugins documentation](plugins.md) for more information and examples. |

[↑ API index](#logger-api)

## Main Logger procedures
Each main method has procedure and function overloads. The function returns
the main row ID, or NULL if no row was stored. See [logging diagnostics](#logging-diagnostics)
for failures after the insert.

Logger commits a successful log insert in its own autonomous transaction.
Rolling back the application transaction leaves that log row intact.
Neither successful nor failed log inserts commit or roll back the caller's
pending work. A log record alone does not establish that the business
transaction committed.

### Best practices
The [levels guide](best-practices.md#logger-levels-guide) recommends when to use each procedure.

### Syntax
Only `log_error` permits omitting `p_text`.

```sql
logger.procedure_name(
  p_text    in varchar2,
  p_scope   in varchar2 default null,
  p_extra   in clob default null,
  p_params  in logger.tab_param default logger.tab_param(),
  p_ref_id  in logger_logs.ref_id%type default null);
```

### Parameters
All main Logger procedures have the same parameters.

| Parameter | Description |
| :--- | :--- |
| `p_text` | Up to 32,767 bytes in PL/SQL. Logger moves messages longer than 4,000 bytes to EXTRA and stores a marker in TEXT. |
| `p_scope` | Optional but recommended. Names the part of the application that logs, for example `package.procedure`. Stored in lowercase in SCOPE. Logger also captures module, action and call stack, but only the scope groups messages consistently. |
| `p_extra` | Additional CLOB data. |
| `p_ref_id` | Reference for this call. NULL uses the [session reference](#reference-id). |
| `p_params` | Parameter values of the calling procedure, collected with [append_param](#append_param). Logger appends them to EXTRA. Pass them to `log_error` in particular. Production usually logs at ERROR, and the values show which input caused the error. |

### Examples
This example applies to all main procedures.

**Writer**

```sql
begin
  logger.log('Debug message', 'demo.levels');
  logger.log_information('Import complete', 'demo.levels');
  logger.log_warning('Retry scheduled', 'demo.levels');
  logger.log_error('Import failed', 'demo.levels');
  logger.log_permanent('Upgrade complete', 'demo.levels');
end;
/
```

**Reader**

```sql
select id, logger_level, text from logger_logs_5_min where scope = 'demo.levels' order by id;
```

This example passes parameters. Their values end up in EXTRA.

**Writer**

```sql
create or replace procedure p_demo_procedure(p_empno number, p_ename varchar2) as
  l_scope constant varchar2(1000) := 'p_demo_procedure';
  l_params logger.tab_param;
begin
  logger.append_param(l_params, 'p_empno', p_empno);
  logger.append_param(l_params, 'p_ename', p_ename);
  logger.log('START', l_scope, null, l_params);
  if p_empno is null then
    raise_application_error(-20001, 'Employee number required');
  end if;
  logger.log('END', l_scope);
exception
  when others then
    logger.log_error('Unhandled exception', l_scope, null, l_params);
    raise;
end p_demo_procedure;
/
exec p_demo_procedure(42, 'Lee')
```

### LOG
Logs at **DEBUG** when the [effective threshold](#logger-levels) and scope allow it.

### LOG_INFORMATION / LOG_INFO
Logs at **INFORMATION** when the [effective threshold](#logger-levels) and scope allow it.

`log_info` is a shortcut wrapper for `log_information`.

### LOG_WARNING / LOG_WARN
Logs at **WARNING** when the [effective threshold](#logger-levels) and scope allow it.

`log_warn` is a shortcut wrapper for `log_warning`.

### LOG_ERROR
Logs at **ERROR** when the [effective threshold](#logger-levels) and scope allow it.

Unlike the other main procedures, `log_error` automatically captures the current Oracle error context at the point of the call:

- `call_stack` has a **4,000-byte budget**. Logger takes up to 3,999 bytes
  of the error stack, adds a line feed, then fills the remaining space with
  the error backtrace followed by the live call stack. Later parts can be
  truncated or absent. This path runs even with INCLUDE_CALL_STACK disabled.
- `text` preserves explicit input. Null input inside a handler defaults to SQLERRM.
- `error_code` captures the active SQLCODE. Outside a handler it is null.
  Both `LOGGER_LOGS_5_MIN` and `LOGGER_LOGS_60_MIN` expose `ERROR_CODE` and `REF_ID`. Historical rows retain NULL error codes.

Call `log_error` inside the exception handler to capture the active error. Without an error stack Logger uses the live call stack.

### LOG_PERMANENT
Logs at **PERMANENT** when the [effective threshold](#logger-levels) and scope allow it.

## Other Logger procedures

### LOG_USERENV

Stores the values of the [USERENV context](https://docs.oracle.com/en/database/oracle/oracle-database/26/sqlrf/SYS_CONTEXT.html) in the EXTRA column of one log entry.

#### Syntax

```sql
log_userenv(
  p_detail_level in varchar2 default 'USER',-- ALL, NLS, USER, INSTANCE,
  p_show_null in boolean default false,
  p_scope in logger_logs.scope%type default null,
  p_level in logger_logs.logger_level%type default null);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_detail_level` | ALL, NLS, USER (default) or INSTANCE. An unknown value logs an entry without any variables and raises no error. |
| `p_show_null` | If true, then variables that have no value will still be displayed. |
| `p_scope` | Scope to log variables under. |
| `p_level` | By default Logger checks DEBUG and stores SYS_CONTEXT. An explicit numeric level [up to TIMING](#logger-levels) controls both. |

#### Example
**Writer**

```sql
exec logger.log_userenv('NLS', p_scope => 'demo.nls')
```

**Reader**

```sql
select text, extra from logger_logs_5_min where scope = 'demo.nls' order by id;
```

**Writer**

```sql
exec logger.log_userenv('USER', p_scope => 'demo.user')
```

**Reader**

```sql
select text, extra from logger_logs_5_min where scope = 'demo.user' order by id;
```

### LOG_CGI_ENV
Stores the CGI environment in the EXTRA column of one log entry. Works only in a web
session, for example in APEX.

#### Syntax

```sql
logger.log_cgi_env(
  p_show_null in boolean default false,
  p_scope in logger_logs.scope%type default null,
  p_level in logger_logs.logger_level%type default null);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_show_null` | If true, then variables that have no value will still be displayed. |
| `p_scope` | Scope to log CGI variables under. |
| `p_level` | By default Logger checks DEBUG and stores SYS_CONTEXT. An explicit numeric level [up to TIMING](#logger-levels) controls both. |

#### Example
**Gateway session with EXECUTE**

```sql
begin
  logger.log_cgi_env(p_scope => 'demo.cgi');
end;
/
```

**Reader**

```sql
select text, extra from logger_logs where scope = 'demo.cgi' order by id;
```

### LOG_CHARACTER_CODES
Shows control characters in a string, such as carriage returns, line feeds and tabs.
The output lines up each character with its code from the SQL function `DUMP`. Tabs
appear as `^` and other control characters as `~`.

#### Syntax

```sql
logger.log_character_codes(
  p_text in varchar2,
  p_scope in logger_logs.scope%type default null,
  p_show_common_codes in boolean default true,
  p_level in logger_logs.logger_level%type default null);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_text` | Text to retrieve character codes for. |
| `p_scope` | Scope to log text under. |
| `p_show_common_codes` | Provides legend of common character codes in output. |
| `p_level` | By default Logger checks DEBUG and stores DEBUG. An explicit numeric level [up to TIMING](#logger-levels) controls both. |

#### Example
**Writer**

```sql
exec logger.log_character_codes('Hello' || chr(9) || 'World', p_scope => 'demo.codes')
```

**Reader**

```sql
select extra from logger_logs_5_min where scope = 'demo.codes' order by id;
```

### LOG_APEX_ITEMS

Captures APEX session state at one point in time, for example in the middle of page
rendering or before and after an AJAX call. The APEX developer toolbar does not show
these intermediate values.

A failed main insert skips both message formatting and item capture. If either
post-processing step fails, Logger rolls back both steps and retains the
original message and ID. Invalid item types still raise a validation error.

#### Syntax
```sql
logger.log_apex_items(
  p_text in varchar2 default 'Logged APEX Items: select * from logger_logs_apex_items where log_id = %s1',
  p_scope in logger_logs.scope%type default null,
  p_item_type in varchar2 default logger.g_apex_item_type_all,
  p_log_null_items in boolean default true,
  p_level in logger_logs.logger_level%type default null);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_text` | Message. Each `%s1` becomes the log ID. If the resulting message exceeds 4,000 bytes, Logger stores it in EXTRA and a marker in TEXT. A resulting message above 32,767 bytes reports `SNAPSHOT_FAILED`. The main row then keeps the original message and no items are captured. |
| `p_scope` | Scope to log text under. |
| `p_item_type` | Selects all, application or page items through the [item type constants](#apex-item-types). A page number captures only the items of that page. |
| `p_log_null_items` | If set to false, null values won't be logged. |
| `p_level` | By default Logger checks DEBUG and stores APEX. An explicit numeric level [up to TIMING](#logger-levels) controls both. The same rules apply to the diagnostic row when APEX is unavailable. |

#### Example
**APEX page process**

```sql
begin
  logger.log_apex_items('Debug Edit Customer', p_scope => 'demo.customer');
end;
```

Paste the block into the page process without a SQL client slash. Run it in an active APEX session at DEBUG.

Only application items with SESSION_STATE_PROTECTION = N are eligible.
Page items must be unrestricted and unencrypted. Eligible native controls
are text fields, text areas, numbers, select lists, popup LOVs, comboboxes, select
one and select many, shuttles, radio groups, checkboxes, switches and date pickers. Password, hidden, upload and unknown controls are
omitted. Unrecognized metadata values also exclude the item. Value N is the
App Builder setting Unrestricted. Application items that only the server may set
are therefore omitted too.

Use `logger.exclude_apex_item('P1_PRIVATE')` before capture to omit a named
application or page item for this session. Names match exactly ignoring case.
Apply exclusions again after reset_session. Metadata cannot identify secrets
in ordinary input fields. Snapshot collection does not alter historical rows.

**Reader with additional APEX snapshot access**

```sql
select l.id, l.text, i.item_name, i.item_value
from logger_logs l
left join logger_logs_apex_items i on i.log_id = l.id
where l.logger_level = 128
  and l.scope = 'demo.customer'
  and l.text = 'Debug Edit Customer'
order by l.id, i.item_name;
```

The stored level for APEX is 128. The left join keeps the main message visible even if no items qualify.

[↑ API index](#logger-api)

## Utility functions

### TOCHAR
Converts a value to VARCHAR2, for example a BOOLEAN that you want to log.

**Note:** `tochar` also works in a no-op installation. You can use it in your own
application code.

The PL/SQL BOOLEAN overload returns `'TRUE'`, `'FALSE'` or SQL NULL.
On Oracle Database 23ai and later the same overload accepts a native SQL
BOOLEAN. For example, `select logger.tochar(true) from dual` returns
`TRUE`. On 19c use BOOLEAN in PL/SQL. To select the intended overload
for NULL, pass a typed BOOLEAN variable.

#### Syntax
```sql
logger.tochar(
  p_val in number | date | timestamp | timestamp with time zone | timestamp with local time zone | boolean
  return varchar2);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_val` | Value (in original data type) |
| `return` | Varchar2 value of `p_val` |

#### Example
**Writer**

```sql
select logger.tochar(sysdate) from dual;
exec dbms_output.put_line(logger.tochar(true))
```

### SPRINTF
Replaces placeholders in a string, similar to `printf` in other languages. A
placeholder is `%s`, `%d` or `%s<n>` with a number `<n>` from 1 to 10.

The following rules are used to handle substitution strings (in order):
- Replaces `%s<n>` with `p_s<n>`, regardless of order that they appear in `p_str`
- Occurrences of `%s` (no number) and `%d` are replaced with `p_s1..p_s10` in order that they appear in `p_str`
- `%%` is escaped to `%`
- Placeholder-looking text inside a substitution value is treated literally and is never formatted again.

**Note:** `sprintf` also works in a no-op installation. You can use it in your own
application code.

#### Syntax
```sql
function sprintf(
  p_str in varchar2,
  p_s1 in varchar2 default null,
  p_s2 in varchar2 default null,
  p_s3 in varchar2 default null,
  p_s4 in varchar2 default null,
  p_s5 in varchar2 default null,
  p_s6 in varchar2 default null,
  p_s7 in varchar2 default null,
  p_s8 in varchar2 default null,
  p_s9 in varchar2 default null,
  p_s10 in varchar2 default null)
  return varchar2;
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_str` | String to apply substitution strings to |
| `p_s<1..10>` | Substitution strings |
| `return` | Formatted string |

#### Example
**Writer**

```sql
select logger.sprintf('hello %s, how are you %s', 'martin', 'today') msg from dual;
select logger.sprintf('hello, %% (escape) %s1', 'martin') msg from dual;
select logger.sprintf('%s1, %s2, %s', 'one', 'two') msg from dual;
```

The last query returns `one, two, one`.

### GET_CGI_ENV
Returns the CGI environment as formatted text. Works only in a web session, for
example in APEX.

#### Syntax
```sql
logger.get_cgi_env(
  p_show_null   in boolean default false)
  return clob;
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_show_null` | If true, variables with no value are included in the output. |
| `return` | Formatted list of CGI variables. |

#### Example
**Gateway session with EXECUTE**

```sql
begin
  dbms_output.put_line(dbms_lob.substr(logger.get_cgi_env, 4000, 1));
end;
/
```

### GET_PREF
The default namespace is `LOGGER`. For LEVEL and INCLUDE_CALL_STACK,
`get_pref` returns the **effective** setting for the current CLIENT_IDENTIFIER.
An unexpired override takes precedence. Expired or absent overrides fall
back to the global preference. Other names and custom namespaces use the
stored value. Missing values return NULL.

To inspect global defaults independently of the caller, use the global
section of `logger.status` or query `LOGGER_PREFS` with appropriate rights.

#### Syntax
```sql
logger.get_pref(
  p_pref_name in logger_prefs.pref_name%type,
  p_pref_type in logger_prefs.pref_type%type default logger.g_pref_type_logger)
  return varchar2
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_pref_name` | Preference to get value for. |
| `p_pref_type` | Preference type |
| `return` | Preference value. |

#### Example
**Writer**

```sql
exec dbms_output.put_line('Logger level = ' || logger.get_pref('LEVEL'))
```

### SET_PREF
Use `set_pref` to create or update a preference. In the regular package,
the change belongs to the **caller's transaction**. The caller sees its
pending change through `get_pref`. ROLLBACK discards pending changes.
Administrative checks and the protection setting displayed by `status` use
the committed value even for the writer. See [preference visibility](operations.md#preference-visibility)
for the effect of SERIALIZABLE transactions on cached reads across sessions.

**Exceptions** — `set_pref('LOGGER', 'ERROR_HISTORY', ...)` commits on its own.
`set_pref('LOGGER', 'LEVEL', ...)` delegates to the autonomous
`set_level`. A successful level change survives caller rollback and leaves
other pending work uncommitted. End any direct change to the same
`LOGGER_PREFS` row first, such as an owner's DELETE. Otherwise the level change
waits for its own caller and fails with ORA-00060. A client override can mask the global
change. The source checkout covers this in `tests/sql/logger/test_session.sql`.

`SET_PREF` supports two modes:

**Custom preferences** (recommended for application use): use your own `p_pref_type` namespace to avoid conflicts with Logger. Any `p_pref_name` value is accepted for custom types; no naming convention is enforced.

**System preferences** (`p_pref_type = 'LOGGER'`): a subset of Logger's own preferences can be changed this way. Read-only preferences (`INSTALL_SCHEMA`, `LOGGER_VERSION`) are rejected. Changing `LEVEL` is routed through `set_level`. Only the installation owner may set `PLUGIN_FN_ERROR`, including `NONE`, even when `PROTECT_ADMIN_PROCS = FALSE`. Changing it writes the new value to `logger_prefs` but does **not** recompile the package automatically — commit the change and run `logger_configure` as the owner to refresh the compile flags. Only the Logger install schema owner may update `LOGGER` preferences when `PROTECT_ADMIN_PROCS = TRUE`.

For LOGGER preferences `LEVEL` and `PURGE_MIN_LEVEL`, pass a level name.
Logger trims surrounding spaces, converts to uppercase and rejects unknown
names. Custom preference values retain their original spelling.

`SET_PREF` creates or updates a value. Values must contain data. Use `DEL_PREF` to
remove unused custom preferences.

#### Syntax
```sql
logger.set_pref(
  p_pref_type in logger_prefs.pref_type%type,
  p_pref_name in logger_prefs.pref_name%type,
  p_pref_value in logger_prefs.pref_value%type);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_pref_type` | Preference namespace. Use your own value to avoid conflicts with Logger. Stored as uppercase. |
| `p_pref_name` | Preference name. Any value is accepted for custom types. Stored as uppercase. |
| `p_pref_value` | Preference value. |

#### Example
**Owner**

```sql
begin
  logger.set_pref('CUSTOM', 'CUST_MY_PREF', 'some value');
  logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS', '14');
  commit;
end;
/
```

For PLUGIN_FN_ERROR, first create the [example procedure](plugins.md#example) and follow its registration steps.

### DEL_PREF
Deletes a custom preference. System preferences are rejected.

#### Syntax
```sql
logger.del_pref(
  p_pref_type in logger_prefs.pref_type%type,
  p_pref_name in logger_prefs.pref_name%type);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_pref_type` | Namespace / type of preference. |
| `p_pref_name` | Custom preference to delete. |

#### Example
**Owner**

```sql
exec logger.del_pref('CUSTOM', 'CUST_MY_PREF')
commit;
```

### PURGE

The optional daily job calls `logger.purge` without arguments. Manual calls
use the same rules. **PERMANENT entries always survive**, including when
the minimum is OFF or PERMANENT.

Both overloads read all purge preferences together in an autonomous
transaction. Commit changes before calling `purge` if they should apply
to this run. Pending changes in the calling session have no effect on the
policy. Rolling back the caller cannot undo committed deletions.

First, the minimum level selects eligible categories. Logger compares the
numeric level with the minimum using `>=`. The default DEBUG (16) includes
DEBUG, TIMING, SYS_CONTEXT and APEX. To include ERROR, WARNING and INFORMATION,
lower the minimum to ERROR (2). Giving ERROR its own retention period alone
does not make it eligible.

For each eligible level, the first available value determines the number of
days to keep.

1. The level-specific preference, for example `PURGE_AFTER_DAYS_ERROR`.
2. The call's `p_purge_after_days` argument.
3. The global `PURGE_AFTER_DAYS` preference (initially 7).

Logger deletes rows strictly older than midnight UTC on the current UTC
date minus the resolved days. A row exactly at the cutoff survives. The
threshold and all applicable cutoffs are checked before any delete.
Invalid stored values such as `abc` raise an error. Before upgrading,
correct zero and negative values. Positive decimal preferences such as
`6,01` round up to 7. Direct purge arguments require whole days.
Each eligible level commits separately,
so a later database error can still leave earlier deletes committed.

#### Syntax
```sql
logger.purge(
  p_purge_after_days in varchar2 default null,
  p_purge_min_level  in varchar2 default null);

logger.purge(
  p_purge_after_days in number default null,
  p_purge_min_level  in number);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_purge_after_days` | Positive whole days. Pass a number or an integer string matching the overload. Zero, negative and fractional arguments are rejected. |
| `p_purge_min_level` | Pass a level name or its numeric constant. Omitted or NULL text uses `PURGE_MIN_LEVEL`. A missing or invalid effective level, numeric NULL, gaps between constants and unknown names raise an error. |

Names accept mixed case and surrounding spaces. Use numeric constants with
the numeric overload. For example, use `logger.g_debug` instead of the string
`'16'`. The numeric overload requires a level.

#### Level-specific preferences

| Preference | Controls retention for |
| :--- | :--- |
| `PURGE_AFTER_DAYS_DEBUG` | `g_debug` entries |
| `PURGE_AFTER_DAYS_INFORMATION` | `g_information` entries |
| `PURGE_AFTER_DAYS_WARNING` | `g_warning` entries |
| `PURGE_AFTER_DAYS_ERROR` | `g_error` entries |
| `PURGE_AFTER_DAYS_TIMING` | `g_timing` entries |
| `PURGE_AFTER_DAYS_SYS_CONTEXT` | `g_sys_context` entries |
| `PURGE_AFTER_DAYS_APEX` | `g_apex` entries |

All `PURGE_AFTER_DAYS_*` values must be positive integers. Decimal values are rounded up (ceiling) on write — e.g. `7.3` becomes `8`, `7.0` becomes `7`.

Set via `logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_ERROR', '90')`.
To return to the global retention, delete the row from `LOGGER_PREFS` as the owner.

#### Example
**Owner**

```sql
-- Default purge (uses PURGE_AFTER_DAYS and PURGE_MIN_LEVEL preferences)
exec logger.purge;

-- Keep error logs 90 days, debug logs 7 days; purge all levels down to ERROR
exec logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_ERROR', '90');
exec logger.set_pref('LOGGER', 'PURGE_AFTER_DAYS_DEBUG', '7');
-- Make the settings visible to the autonomous purge transaction.
commit;
exec logger.purge(p_purge_min_level => logger.g_error_name);

-- The minimum above applies to that call only. Set it for the daily job as well.
exec logger.set_pref('LOGGER', 'PURGE_MIN_LEVEL', 'ERROR');
commit;

-- DEBUG still keeps 7 days. Other eligible levels without their own
-- setting use 3 days. ERROR remains outside the threshold.
exec logger.purge(p_purge_after_days => '3', p_purge_min_level => logger.g_debug_name);
```

### PURGE_ALL
Deletes entries above PERMANENT immediately, ignoring age and retention settings. PERMANENT entries survive.

#### Syntax
```sql
logger.purge_all;
```

#### Parameters
No parameters.

#### Example
**Owner**

```sql
exec logger.purge_all;
```

### STATUS
Prints the current status and configuration of Logger.

#### Syntax
```sql
logger.status(
  p_output_format in varchar2 default null); -- SQL-DEVELOPER | HTTP | HTML | DBMS_OUTPUT
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_output_format` | Format names ignore case and surrounding spaces. Omit the argument or pass NULL for automatic selection based on the web gateway environment. |

| Format | Destination | Content |
| --- | --- | --- |
| `DBMS_OUTPUT` | DBMS_OUTPUT | Plain text |
| `SQL-DEVELOPER` | DBMS_OUTPUT | HTML fragments |
| `HTTP`, `HTML` | HTP | HTML fragments for a web response |

All HTML formats escape labels and values, including the client identifier.
Use `DBMS_OUTPUT` explicitly for terminal scripts. Earlier versions treated
an explicit `HTML` as plain text despite the documented format.

#### Example
**Writer**

```sql
exec logger.status
```

The flags and job states reflect the installation. The global level and any client override appear separately.

### SQLPLUS_FORMAT

**Deprecated.** `logger.sqlplus_format` prints commands via DBMS_OUTPUT.
To apply the settings directly, run this script in SQL*Plus or SQLcl
from the extracted release directory. It changes only the client session.

```sql
@scripts/sqlplus_format.sql
```

### NULL_GLOBAL_CONTEXTS
**Deprecated.** This procedure has no effect. Existing callers can remove
it. This call cannot invalidate the shared PL/SQL function result cache.
See [preference visibility](operations.md#preference-visibility). The debug-only `save_global_context` procedure
also remains callable as a deprecated no-op. With PL/SQL warnings enabled,
references to these procedures or `g_context_name` can produce PLW-06020.

```sql
logger.null_global_contexts;
```

#### Parameters
No parameters.

### CONVERT_LEVEL_CHAR_TO_NUM
For 3.1.1 compatibility this converter expects exact uppercase names and
returns `-1` for unknown names and NULL. This sentinel is not a level.
Use `ok_to_log` for logging decisions.

#### Syntax
```sql
logger.convert_level_char_to_num(
  p_level in varchar2)
  return number;
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_level` | Level name. |
| `return` | Level number |

#### Example
**Writer**

```sql
select logger.convert_level_char_to_num(p_level => 'DEBUG') level_number
from dual;
```

### CONVERT_LEVEL_NUM_TO_CHAR
Converts a numeric level to its name. An undefined number or NULL returns NULL.

#### Syntax
```sql
logger.convert_level_num_to_char(
  p_level in logger_logs.logger_level%type)
  return varchar2;
```

#### Example
**Writer**

```sql
select logger.convert_level_num_to_char(p_level => 16) level_name
from dual;
```
Returns `DEBUG`.

### DATE_TEXT_FORMAT
Returns the time difference (in nicely formatted string) of `p_date` compared to
`p_date_stop`, which defaults to now (`sysdate`). Both dates must use the same
time basis. Earlier dates produce `2 days ago`, later dates produce
`in 2 days` and equal dates produce `0 seconds ago`. A missing date or
reference returns NULL. The terse view uses a UTC reference. A legacy
local timestamp left unchanged on upgrade can appear to be in the future.

#### Syntax
```sql
logger.date_text_format (
  p_date in date,
  p_date_stop in date default sysdate)
  return varchar2;
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_date` | Date to compare |
| `p_date_stop` | Reference date in the same time basis. Default: `sysdate`. |
| `return` | Time difference between `p_date` and the reference date. |

#### Example
**Writer**

```sql
select logger.date_text_format(sysdate-1) date_diff
from dual;
```

### GET_CHARACTER_CODES
Returns the output of `log_character_codes` instead of logging it.

#### Syntax
```sql
logger.get_character_codes(
  p_string        in varchar2,
  p_show_common_codes   in boolean default true)
  return varchar2;
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_string` | String to get codes for. |
| `p_show_common_codes` | Display legend of common character codes. |
| `return` | String with character codes. |

#### Example
**Writer**

```sql
select logger.get_character_codes('Hello World') char_codes
from dual;
```

### APPEND_PARAM

Appends a named value to a parameter collection. All main procedures accept the
collection as `p_params` and store the values in EXTRA. Logger converts each value to
text, so no explicit conversion is needed.

An empty parameter array starts at index 1. Each append uses the next index
after the highest existing one. For example, after deleting index 2 from
a three-element array, the next append writes index 4. Logger preserves
index 3 and logs the remaining parameters in index order.

BOOLEAN values use the same conversion as [TOCHAR](#tochar). A NULL
BOOLEAN still appends a named parameter with a NULL value.

#### Syntax
```sql
logger.append_param(
  p_params in out nocopy logger.tab_param,
  p_name in varchar2,
  p_val in <various_data_types>);

logger.append_param(
  p_params in out nocopy logger.tab_param,
  p_name in varchar2,
  p_val in clob,
  p_length in number default 4000);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_params` | Param array to append parameter value to. |
| `p_name` | Name of the parameter. |
| `p_val` | Value (in original data type). |
| `p_length` | CLOB only. Number of characters to keep from the start, 4,000 by default and at most 8,000. Characters outside the Unicode BMP, such as emoji, count as two. The rest is cut without a marker. NULL uses the default. Zero or a negative number stores an empty value. Pass a complete CLOB through `p_extra`. |

#### Example
**Writer**

```sql
create or replace procedure demo_parameters(p_order_id number) as
  l_scope constant varchar2(1000) := 'demo_parameters';
  l_params logger.tab_param;
begin
  logger.append_param(l_params, 'p_order_id', p_order_id);
  logger.append_param(l_params, 'valid', p_order_id is not null);
  logger.log('Checking order', l_scope, null, l_params);
  if p_order_id is null then
    raise_application_error(-20002, 'Order ID required');
  end if;
exception
  when others then
    logger.log_error('Order check failed', l_scope, null, l_params);
    raise;
end demo_parameters;
/
exec demo_parameters(42)
```

### OK_TO_LOG
Reports whether Logger would store an entry at this level. Use it before expensive
preparation that only serves logging, such as a loop over a collection.

The result includes client overrides. With `p_scope` it also includes the session's
[scope filters](#scope-filters). A denied scope, or one missing from a non-empty allow
list, returns FALSE regardless of the level.

Main logging calls already make this check. Direct inserts bypass it.

#### Syntax
```sql
logger.ok_to_log(
  p_level in varchar2, -- or logger_logs.logger_level%type (numeric)
  p_scope in logger_logs.scope%type default null)
  return boolean;
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_level` | Unknown names, undefined numbers and NULL return FALSE. Level names accept mixed case and surrounding spaces. Pass either the name (e.g. `'DEBUG'`) or the numeric constant (e.g. `logger.g_debug`). |
| `p_scope` | Optional. When provided, also evaluates the session's scope filters for that scope. Omitted or `null`, scope filters are not applied. |
| `return` | Whether or not level (and scope, if given) will be logged. |

#### Example
**Writer**

```sql
declare
  type typ_array is table of number index by pls_integer;
  l_array typ_array;
begin
  -- Load test data
  for x in 1..3 loop
    l_array(x) := x;
  end loop;

  -- Only log if logging is enabled
  if logger.ok_to_log(logger.g_debug) then
    for x in 1..l_array.count loop
      logger.log(l_array(x));
    end loop;
  end if;
end;
/
```

Use `logger.log('test')` directly for a simple message. An extra eligibility check would duplicate work.

### INS_LOGGER_LOGS

Use this low-level API for an explicit insert. For ordinary logging, use the
[main functions](#main-logger-procedures) to obtain the row ID.

This procedure bypasses level checks and scope filters and skips
plugin dispatch. A successful insert commits autonomously. A failed
insert rolls back only the logging transaction and returns NULL in both
`po_id` and `last_log_id`. Check `last_log_status` for `INSERT_FAILED` and
`last_log_error_code` for the Oracle error before the next logging call.

#### Syntax
```sql
logger.ins_logger_logs(
  p_logger_level in logger_logs.logger_level%type,
  p_text in varchar2 default null,
  p_scope in logger_logs.scope%type default null,
  p_call_stack in logger_logs.call_stack%type default null,
  p_unit_name in logger_logs.unit_name%type default null,
  p_line_no in logger_logs.line_no%type default null,
  p_extra in logger_logs.extra%type default null,
  po_id out nocopy logger_logs.id%type,
  p_ref_id in logger_logs.ref_id%type default null);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_logger_level` | Numeric [entry level](#logger-levels). |
| `p_text` | Text column. |
| `p_scope` | Scope. |
| `p_call_stack` | PL/SQL call stack. |
| `p_unit_name` | Unit name (this is usually the calling procedure). |
| `p_line_no` | Line number. |
| `p_extra` | Extra CLOB. |
| `po_id` | Logger ID (out). Remains the eighth positional parameter. |
| `p_ref_id` | Overrides the session-level reference ID (set via `logger.set_ref_id`) for this single log entry. If omitted, the session-level value is used. |

The `ref_id` column is populated automatically from the session's current reference ID (set via `logger.set_ref_id`). Pass `p_ref_id` to override it for a single entry.

This call writes the current [UTC timestamp](#timestamps). There is no `p_time_stamp` parameter.

#### Example
**Writer**

```sql
declare
  l_id number;
begin
  logger.ins_logger_logs(p_logger_level => logger.g_debug,
    p_text => 'Custom insert', p_scope => 'demo.direct', po_id => l_id);
  dbms_output.put_line(coalesce(to_char(l_id), logger.last_log_status));
end;
/
```

## Timestamps

Logger writes UTC (`sys_extract_utc(systimestamp)`) to `logger_logs.time_stamp`
for new rows. An upgrade leaves existing values unchanged. If 3.1.1 wrote
local time, those rows still contain local time unless you
[convert them to UTC](upgrade.md#utc-timestamps-and-optional-conversion).

`LOGGER_LOGS_5_MIN` and `LOGGER_LOGS_60_MIN` interpret every stored value
as UTC and expose two timestamp columns:

| Column | Type | Value |
| :--- | :--- | :--- |
| `time_stamp` | `TIMESTAMP` | Current local time of the database server, as in 3.1.1 — suitable for display |
| `time_stamp_utc` | `TIMESTAMP` | Stored value without conversion, including any legacy local timestamps |

The views use the current offset of the server for all rows. Right after a clock change
they show earlier entries shifted by one hour. `time_stamp_utc` is not affected.

The view filter always compares against `sys_extract_utc(systimestamp)` to avoid session-timezone drift.

`logger_logs_terse.time_ago` compares the stored timestamp directly with the
current UTC time. Its age calculation does not depend on the server's local
time zone.

For rows known to contain UTC, convert to the session time zone as follows.

**Reader**

```sql
select id, from_tz(time_stamp, 'UTC') at local as time_stamp_local
from logger_logs order by id desc fetch first 5 rows only;
```

## Reference ID

### SET_REF_ID
Sets a reference ID for the session. Logger writes it to `ref_id` in every later entry.
Use it to find all entries of one job run, batch or request.

Call `clear_ref_id` when the unit of work ends. In connection pools, call
[`reset_session`](#session-reset) before returning a connection. It clears the reference
ID along with all other request state.

#### Syntax
```sql
logger.set_ref_id(p_ref_id in varchar2);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_ref_id` | Free-form reference string. The caller is responsible for namespacing, e.g. `'JOB:42'`, `'BATCH:2026-06-06:RUN_3'`, `'REQUEST:abc-123'`. |

#### Example
**Writer**

```sql
begin
  logger.set_ref_id('JOB:42');
  logger.log('Starting batch', 'my_pkg.run_batch');
  logger.log('Batch complete', 'my_pkg.run_batch');
  logger.clear_ref_id;
exception
  when others then
    logger.clear_ref_id;
    raise;
end;
/
```

**Reader**

```sql
select time_stamp, scope, text from logger_logs where ref_id = 'JOB:42' order by id;
```

### CLEAR_REF_ID
Clears the session reference. Subsequent entries have a NULL reference unless a call supplies its own `p_ref_id`.

#### Syntax
```sql
logger.clear_ref_id;
```

#### Parameters
No parameters.

#### Example
**Writer**

```sql
exec logger.clear_ref_id
```

## Scope filters

Scope filters apply to calls that check `ok_to_log` with a non-null scope.
They are session-local. The low-level [direct insert](#ins_logger_logs)
bypasses both lists.

Two independent filter lists are available:

- **Deny list** (`deny_scope`): a match suppresses the call even when the threshold allows it.
- **Allow list** (`allow_scope`): when non-empty, only scopes matching an entry are logged. Scopes not on the list are suppressed.

If both lists are non-empty, the deny list is checked first. All pattern matching is case-insensitive and supports SQL `LIKE` wildcards (`%`, `_`).

All filters are session-local and disappear when the session ends.

### DENY_SCOPE

Adds a scope pattern to the deny list. A matching scope fails the eligibility check, even if the current logging level would normally include it.

#### Syntax
```sql
logger.deny_scope(p_scope in varchar2);
```

#### Parameters
| Parameter | Description |
| :--- | :--- |
| `p_scope` | Scope pattern to suppress. Supports `LIKE` wildcards (e.g. `'myapp.legacy%'`). Case-insensitive. |

#### Example
**Writer**

```sql
-- Suppress all logs from the legacy module for this session
exec logger.deny_scope('myapp.legacy%')

exec logger.log('Still noisy', 'myapp.legacy.old_proc')
exec logger.log('Relevant',    'myapp.payments.process')
```

### ALLOW_SCOPE

Adds a scope pattern to the allow list. While the list is not empty, Logger stores only
matching scopes. Use it to focus on one part of the code.

#### Syntax
```sql
logger.allow_scope(p_scope in varchar2);
```

#### Parameters
| Parameter | Description |
| :--- | :--- |
| `p_scope` | Scope pattern to allow. Supports `LIKE` wildcards (e.g. `'myapp.payments%'`). Case-insensitive. |

#### Example
**Writer**

```sql
-- Focus only on the payments module for this session
exec logger.allow_scope('myapp.payments%')

exec logger.log('Relevant',    'myapp.payments.process')
exec logger.log('Not relevant','myapp.orders.create')
```

### UNSET_SCOPE

Removes a scope pattern from both the deny list and the allow list.

#### Syntax
```sql
logger.unset_scope(p_scope in varchar2);
```

#### Parameters
| Parameter | Description |
| :--- | :--- |
| `p_scope` | The exact pattern to remove (must match the value passed to `deny_scope` or `allow_scope`). |

#### Example
**Writer**

```sql
exec logger.unset_scope('myapp.legacy%')
```

### CLEAR_SCOPE_FILTERS

Empties the deny list and the allow list. All scopes are logged again.

#### Syntax
```sql
logger.clear_scope_filters;
```

#### Example
**Writer**

```sql
exec logger.clear_scope_filters
```

[↑ API index](#logger-api)

## Log buffer

Production often runs at ERROR, so the steps before an error are missing. The
buffer keeps the most recent calls of a session in memory, even those below
the active level. Store the history together with the error.

**Writer**

```sql
create or replace procedure demo_buffer(p_order_id in number)
as
  l_scope constant varchar2(1000) := 'demo_buffer';
  l_history clob;
begin
  logger.begin_buffer;
  logger.log('Order loaded', l_scope);
  logger.log('Discount calculated', l_scope);
  if p_order_id is null then
    raise_application_error(-20004, 'Order ID required');
  end if;
  logger.end_buffer;
exception
  when others then
    -- End the buffer first, so it cannot outlive the request.
    l_history := logger.buffer_snapshot;
    logger.end_buffer;
    logger.log_error('Order failed', l_scope, l_history);
    raise;
end demo_buffer;
/
exec demo_buffer(42)
```

After a failed call, `EXTRA` of the error row contains the two steps with their UTC times.

- The buffer records `log`, `log_information`, `log_warning` and `log_error`,
  including calls that Logger also stores in the table.
- Calls blocked by a [scope filter](#scope-filters) or an effective level of OFF are not recorded.
- The number of entries is the only limit for the whole buffer. The oldest entries go first.
  Each text keeps at most 1024 bytes and all parameters 512 bytes. See
  [memory per session](operations.md#memory-for-log-histories).
- This buffer is never written by itself. For that, see the [automatic error history](#automatic-error-history). It contains whatever the application logged.
  Stored with an error, it is kept as long as that error, even if separate DEBUG rows would
  be purged earlier. An [error plugin](plugins.md) receives it as part of `EXTRA`.
- All code in the same session with EXECUTE on LOGGER can read the history, even without
  access to the log tables. Other sessions cannot.
- Call `logger.reset_session` or `end_buffer` when a request ends. In a connection pool the
  next request otherwise finds the history of the previous one.
- Recording a suppressed call costs about three to four times as much as skipping it.
- The buffer cannot be started or stopped inside an error plugin. A no-op installation
  accepts all calls, and `buffer_snapshot` returns NULL.

If the internal package `LOGGER_BUFFER` is recompiled while a buffer is active, log calls
continue and the snapshot names the error instead of the history. The next `begin_buffer` can raise
ORA-04068 once. Calling it again starts a new buffer.

### Automatic error history

The owner can switch on a history for all sessions without changing the application.
Logger then keeps the last suppressed calls of each session and writes them to
`LOGGER_LOGS` as individual rows when it stores an error.

**Owner**

```sql
exec logger.set_pref('LOGGER', 'ERROR_HISTORY', '100')
```

`0` switches it off, which is the default. The maximum is 1000. Like LEVEL, the setting takes
effect immediately, also in running sessions, and survives a rollback of the caller.

**Reader**

```sql
select time_stamp, logger_level, scope, text
  from logger_logs
 where id = :error_id
    or extra like 'History of log entry ' || :error_id || chr(10) || '%'
 order by time_stamp, id;
```

- The rows keep the level, scope, reference ID and time of the call. `EXTRA` names the error
  and contains the first four parameters. Module, action and client are those at the time of
  the error. Calls that Logger stored anyway are not written again.
- Their IDs are higher than that of the error. Sort by `TIME_STAMP`.
- Like the log buffer, it covers `log`, `log_information`, `log_warning` and `log_error` and has
  the same limits for text and parameters. `[truncated]` in `EXTRA` marks shortened entries.
- Scope filters and a level of OFF apply. An active client override discards the history,
  and the session keeps none while it lasts.
- A new size applies to the running history and keeps its newest entries.
- `reset_session` and another client identifier start a new history. Logger notices another
  identifier with the next call that reads the level. In a connection pool call `reset_session`
  for each request, otherwise an error can also show calls of the previous one.
- `begin_buffer` discards the automatic history. Until `end_buffer` the application controls
  the buffer and Logger writes no rows. `buffer_snapshot` and `end_buffer` do not apply to the
  automatic history.
- The error comes first. If Logger cannot write the history, the error keeps its ID and status
  and `log_failure_count` increases.
- The rows follow the retention of their own level. The default purge removes DEBUG rows
  earlier than the error.
- Error plugins receive only the error itself. Calls that a trigger on `LOGGER_LOGS` makes
  while Logger writes the history are not recorded.

### BEGIN_BUFFER

Starts an empty buffer. A running buffer is discarded.

#### Syntax
```sql
logger.begin_buffer(
  p_detail in varchar2 default 'TEXT',
  p_max_entries in pls_integer default 64);
```

#### Parameters
| Parameter | Description |
| :--- | :--- |
| `p_detail` | `TEXT` records level, scope, reference ID and text. `PARAMS` adds the first four parameters. |
| `p_max_entries` | Number of calls to keep, 1 to 1000. It determines the [memory per session](operations.md#memory-for-log-histories). |

### BUFFER_SNAPSHOT

Returns the history as readable text, oldest entry first, and keeps the
buffer running. Returns NULL without a buffer or before the first call.

#### Syntax
```sql
logger.buffer_snapshot
  return clob;
```

### END_BUFFER

Stops recording and discards the history.

#### Syntax
```sql
logger.end_buffer;
```

[↑ API index](#logger-api)

## Set logging level

Logger has a global level, optional levels per scope and optional overrides for
single client identifiers. An active client override takes precedence, followed by
the longest matching scope and the global level. [Scope filters](#scope-filters) of the
session always come first.

This keeps production at ERROR and still lets you log one user, session or job at DEBUG.
The session to be logged must carry the identifier. Set it there with
`dbms_session.set_identifier`, as the
[batch example](best-practices.md#debugging-a-running-process-with-client-specific-levels) shows.

Every package consumer may set and remove overrides, for any identifier. This is
intended, because the application assigns the identifiers. See
[ADR-0021](adr/ADR-PLSQL-LOGGER-0021-bound-client-overrides.md). An override applies to
all sessions with that identifier in the same Logger installation, regardless of
their schema.

An override can also set the call stack option. It expires after a set period unless
you remove it earlier.

This query lists the current overrides.
**Owner**

```sql
select client_id, logger_level, include_call_stack, expiry_date from logger_prefs_by_client_id;
```

### SET_LEVEL

Sets the global level or a client override. Names accept mixed case and surrounding
spaces. Embedded spaces and unknown levels raise an error. Numeric level
constants remain supported.

An explicit global level change recreates a missing `LOGGER.LEVEL` row
with the requested value. This also applies to `set_pref('LOGGER','LEVEL',...)`.
A client override leaves the global row untouched. Until the row
is restored, normal logging without an active override remains suppressed.

#### Syntax
```sql
logger.set_level(
  p_level in varchar2 default logger.g_debug_name,
  p_client_id in varchar2 default null,
  p_include_call_stack in varchar2 default null,
  p_client_id_expire_hours in number default null
);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_level` | Pass a name or defined integer level. See [Constants](#logger-levels). `SYS_CONTEXT` and `APEX` are deprecated as filter levels and automatically map to `DEBUG`; `TIMING` is a valid filter level and is not remapped. |
| `p_client_id` | Null changes the global level. A supplied identifier sets a persistent override. Protected mode requires the installation owner for the global level only. Any package consumer can set an override for any identifier. Expiry takes effect on access even without cleanup. |
| `p_include_call_stack` | For a client override, pass TRUE or FALSE. Omitting the flag copies the global preference on both insert and update, regardless of the calling session. A global level change validates but otherwise ignores this argument. Use `set_pref` for the global setting. |
| `p_client_id_expire_hours` | Client lifetime in hours. Fractions are valid, zero expires immediately and negative values fail. Omit to use the positive integer preference `PREF_BY_CLIENT_ID_EXPIRE_HOURS`. The deadline follows the database host clock (`SYSDATE`). A daylight-saving change during the lifetime shifts the actual duration by one hour. |

#### Example
Set the global level.
**Owner**

```sql
exec logger.set_level(logger.g_debug_name);
```

For a client override use a stable identifier, such as `nightly_import`.
Run the following in a disposable owner session with no existing identifier.

**Owner**

```sql
exec logger.set_level('ERROR', 'nightly_import')
exec dbms_session.set_identifier('nightly_import')
exec dbms_output.put_line(logger.get_pref('LEVEL'))
exec dbms_session.clear_identifier
exec logger.unset_client_level('nightly_import')
```

The effective level during the example is ERROR. In APEX inspect
`sys_context('USERENV', 'CLIENT_IDENTIFIER')` in the target session before choosing the identifier.

### UNSET_CLIENT_LEVEL
The `unset_client_level(p_client_id => ...)` overload removes the named override, even if it is active.
The parameterless overload removes expired rows only. Any package consumer can
call both. Expired settings stop applying even without the
optional cleanup job.

**Owner**

```sql
exec logger.unset_client_level('my_client_id')
exec logger.unset_client_level
```

### SET_SCOPE_LEVEL

Sets the level for a scope and everything below it, in all sessions without an
active client override. Use it to trace one module in production or to
quiet a noisy one. Running sessions follow the change without reconnecting.

A rule for `orders` covers `orders` and `orders.invoice`, but not `orders2`.
If several rules match, the longest scope wins. The rule can raise or lower the level.
Where OFF is the effective level, errors are suppressed as well. A longer rule or an
active client override can still enable logging below a scope set to OFF.

#### Syntax
```sql
logger.set_scope_level(
  p_scope in varchar2,
  p_level in varchar2,
  p_expire_hours in number);
```

#### Parameters
| Parameter | Description |
| :--- | :--- |
| `p_scope` | Scope without a wildcard, at most 1000 bytes. Case-insensitive. An existing rule for the same scope is replaced. |
| `p_level` | Name or integer of OFF, PERMANENT, ERROR, WARNING, INFORMATION, DEBUG or TIMING. |
| `p_expire_hours` | Lifetime in hours, fractions allowed. Required. NULL keeps the rule until you remove it. |

Protected mode requires the installation owner, as for the global level. At most 32 rules can be
active. Changes survive a rollback of the caller and leave a log entry. A no-op installation
raises ORA-20000.

#### Example
**Owner**

```sql
exec logger.set_scope_level('orders', 'DEBUG', 2)
exec logger.set_scope_level('orders.poll', 'ERROR', null)
exec logger.status
exec logger.unset_scope_level('orders')
exec logger.unset_scope_level('orders.poll')
```

### UNSET_SCOPE_LEVEL

Removes the rule for exactly this scope. Rules below it stay. Protected mode requires the
installation owner. A missing rule is not an error.

#### Syntax
```sql
logger.unset_scope_level(p_scope in varchar2);
```

### UNSET_CLIENT_LEVEL_ALL
Removes all client overrides, even if they have not expired.

#### Syntax
```sql
logger.unset_client_level_all;
```

#### Parameters
No parameters.

#### Example
**Owner**

```sql
exec logger.unset_client_level_all;
```

[↑ API index](#logger-api)

## Timing procedures

Logger provides lightweight named timers. Each timer is started with `time_start` and stopped with one of the `time_stop` variants. Indentation reflects the number of active timer names.
Starting an active name again restarts it. One stop measures from the most
recent start and removes that name. Use distinct names for recursive calls
that need separate measurements.

Start and stop sample the database clock in UTC. Changing the session
time zone or crossing a daylight-saving transition does not change the
measured duration. System clock adjustments can still affect it. Start
and stop in the same session and complete measurements before replacing
the package.

With `p_level` omitted or null, each timer call checks the DEBUG threshold
and stores a TIMING entry, as in 3.1.1. An explicit `p_level` controls both
the threshold and the stored level. For example, `p_level => logger.g_timing`
suppresses the entry when Logger is set to DEBUG. Start and stop calls
evaluate their own parameters.

### Timing procedures example

**Writer**

```sql
begin
  logger.time_reset;
  logger.time_start('foo', p_scope => 'demo.timing');
  logger.time_start('bar', p_scope => 'demo.timing');
  logger.time_stop('bar', p_scope => 'demo.timing');
  logger.time_stop('foo', p_scope => 'demo.timing');
end;
/
```

**Reader**

```sql
select text from logger_logs_5_min where scope = 'demo.timing' order by id;
```

Expect START for foo and bar, then STOP for bar and foo. The inner timer is indented. Durations vary.

### TIME_RESET
Resets all timers.

#### Syntax
```sql
logger.time_reset;
```

#### Parameters
No parameters.

#### Example
**Writer**

```sql
exec logger.time_reset
```

### TIME_START
Starts a named timer.

#### Syntax
```sql
logger.time_start(
  p_unit         in varchar2,
  p_log_in_table in boolean  default true,
  p_scope        in varchar2 default null,
  p_level        in number   default null);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_unit` | Timer name, at most 255 bytes. |
| `p_log_in_table` | The second argument is the 3.1.1 Boolean flag. False starts the timer without logging a start row. |
| `p_scope` | Scope written to `LOGGER_LOGS`. |
| `p_level` | Explicit threshold and stored level. Null checks DEBUG and stores TIMING. |

#### Example
See [Timing Procedures Example](#timing-procedures-example).

### TIME_STOP
Stops a timer and logs the result in `LOGGER_LOGS`.

#### Syntax
```sql
logger.time_stop(
  p_unit  in varchar2,
  p_scope in varchar2 default null,
  p_level in number   default null);
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_unit` | Timer to stop. |
| `p_scope` | Scope written to `LOGGER_LOGS`. |
| `p_level` | Explicit threshold and stored level. Null checks DEBUG and stores TIMING. |

#### Example
See [Timing Procedures Example](#timing-procedures-example).

### TIME_STOP (with Return)
Stops a timer and returns the elapsed time as a formatted string. Logging is optional.
The function and the procedure's STOP line use `HH:MM:SS` with up to six
fractional digits. Whole seconds have no decimal point, for example
`00:00:10`. Durations of at least 24 hours include a day count, so
`1 01:02:03.12` means one day, one hour, two minutes and 3.12 seconds.

#### Syntax
```sql
logger.time_stop(
  p_unit         in varchar2,
  p_scope        in varchar2 default null,
  p_log_in_table in boolean  default true,
  p_level        in number   default null)
  return varchar2;
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_unit` | Timer to stop. |
| `p_scope` | Scope written to `LOGGER_LOGS`. |
| `p_log_in_table` | Store result in `LOGGER_LOGS`. |
| `p_level` | Explicit threshold and stored level. Null checks DEBUG and stores TIMING. |
| `return` | Elapsed time as a formatted string (e.g. `00:00:01.000843`). |

#### Example
**Writer**

```sql
declare
  l_result varchar2(100);
begin
  logger.time_start('my_timer');
  -- ... work ...
  l_result := logger.time_stop('my_timer');
  dbms_output.put_line(l_result);
end;
/
```

### TIME_STOP_SECONDS
Stops a timer and returns the elapsed time in seconds. Logging is optional.

#### Syntax
```sql
logger.time_stop_seconds(
  p_unit         in varchar2,
  p_scope        in varchar2 default null,
  p_log_in_table in boolean  default true,
  p_level        in number   default null)
  return number;
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_unit` | Timer to stop. |
| `p_scope` | Scope written to `LOGGER_LOGS`. |
| `p_log_in_table` | Store result in `LOGGER_LOGS`. |
| `p_level` | Explicit threshold and stored level. Null checks DEBUG and stores TIMING. |
| `return` | Elapsed time in seconds as `number`. |

#### Example
**Writer**

```sql
declare
  l_elapsed number;
begin
  logger.time_start('my_timer');
  -- ... work ...
  l_elapsed := logger.time_stop_seconds('my_timer');
  dbms_output.put_line('Elapsed: ' || l_elapsed || ' seconds');
end;
/
```

### TIME_STOP_DS_INTERVAL
Stops a timer and returns the elapsed time as an `interval day to second`. Logging is optional.

#### Syntax
```sql
logger.time_stop_ds_interval(
  p_unit         in varchar2,
  p_scope        in varchar2 default null,
  p_log_in_table in boolean  default true,
  p_level        in number   default null)
  return interval day to second;
```

#### Parameters

| Parameter | Description |
| :--- | :--- |
| `p_unit` | Timer to stop. |
| `p_scope` | Scope written to `LOGGER_LOGS`. |
| `p_log_in_table` | Store result in `LOGGER_LOGS`. |
| `p_level` | Explicit threshold and stored level. Null checks DEBUG and stores TIMING. |
| `return` | Elapsed time as `interval day to second`. |

#### Example
**Writer**

```sql
declare
  l_elapsed interval day to second;
begin
  logger.time_start('my_timer');
  -- ... work ...
  l_elapsed := logger.time_stop_ds_interval('my_timer');
  dbms_output.put_line('Elapsed: ' || l_elapsed);
end;
/
```

---

[← Documentation](README.md) · [Back to top](#logger-api) · [Operations guide →](operations.md)

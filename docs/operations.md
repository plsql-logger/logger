[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Operations guide

[Configuration](#configuration) · [Read the logs](#read-the-logs) · [Maintenance](#maintenance) · [Storage](#storage-of-large-values) · [Data Pump](#data-pump)

This guide covers the settings and the upkeep of an installed Logger.

## Configuration

Run configuration changes as the installation owner.

### Logger levels

See [Logger levels](logger-api.md#logger-levels) for all levels and their order.

### Enable

Enable logging for all callers without an override.

```sql
exec logger.set_level(logger.g_debug);
```

### Disable

Set OFF to suppress normal logging at the global level. Client overrides, scope
rules and direct inserts can still produce entries.

```sql
exec logger.set_level(logger.g_off);
```

ERROR is often the better choice, because errors remain visible.

```sql
exec logger.set_level(logger.g_error);
```

### Client-specific configuration

An override changes the level for one client identifier. See
[Set logging level](logger-api.md#set-logging-level) for details and examples.

### Levels per scope

A scope rule changes the level of one module in all sessions without an active
client override. See [SET_SCOPE_LEVEL](logger-api.md#set_scope_level).

```sql
exec logger.set_scope_level('orders', 'DEBUG', 2)
exec logger.unset_scope_level('orders')
```

`logger.status` lists the active rules. Running sessions follow a change with
their next call, also after direct DML on LOGGER_SCOPE_LEVELS. Prefer the API, because
it checks the values. Uncommitted direct DML also blocks `set_level` until it ends.

TRUNCATE, FLASHBACK TABLE and DML while the trigger is disabled do not announce
the change. Sessions then keep their previous rules. Run [`validate_logger`](#revalidating-an-installation) or
set any rule to put the table contents into effect.

Median time of a suppressed call with a scope and without a client identifier on
Oracle Database 19.33, in microseconds. Standard Edition 2 has no result cache, so each
call reads the global level from its table.

| | Enterprise Edition | Standard Edition 2 |
| :--- | ---: | ---: |
| Logger 27.1.0 | 2.7 | 12.9 |
| No rules | 2.8 | 13.4 |
| Eight rules, no match | 5.9 | 17.1 |
| Eight rules, match | 8.3 | 19.9 |

A change of a rule took about 0.8 ms. Each running session then reloads the rules once.

### Error history

See which steps led to an error while the level stays at ERROR. The setting applies to
all sessions.

```sql
exec logger.set_pref('LOGGER', 'ERROR_HISTORY', '100')
```

Each error can then add up to this many rows. Median time of a suppressed call with
a scope, in microseconds:

| | Enterprise Edition 23.26.4 | Standard Edition 2 19.33 |
| :--- | ---: | ---: |
| History off | 3.8 | 13.8 |
| History on, short text | 13.6 | 24.4 |
| History on, text and parameters at their limits | 24.6 | 37.6 |

An error alone took about 0.2 ms, with 100 rows 6 to 12 ms and with 1000 rows 65 to 140 ms.
Under sustained writes with entries at their limits, single errors with 1000 rows took up to
27 seconds, because the database waited for log file switches and other I/O. Ordinary errors with the
same number of rows also waited for seconds.

We recommend 100. Use up to 500 for long processes whose cause lies further back, and more only
for a limited time. See [automatic error history](logger-api.md#automatic-error-history) for
the query and connection pools, and [memory](#memory-for-log-histories) before you choose a size.

### Status

Show the current configuration.

```sql
set serveroutput on
exec logger.status
```

On a fresh regular installation, expect these lines before changing settings.

```text
Debug Level              : DEBUG
Capture Call Stack       : TRUE
Protect Admin Procedures : TRUE
```

The version, APEX and job details depend on the installation.

### Preferences

Use [`logger.set_pref`](logger-api.md#set_pref) to change LOGGER_PREFS.
During regular operation BIU_LOGGER_PREFS rejects direct INSERT and UPDATE.
It does not intercept DELETE. Use `logger.del_pref` for custom preferences
and restrict table privileges accordingly.

| Preference | Description |
| :--- | :--- |
| `INCLUDE_CALL_STACK` | Capture the call stack for ordinary messages. Client overrides can change this. [LOG_ERROR](logger-api.md#log_error) captures the error context independently. |
| `INSTALL_SCHEMA` | Schema that Logger is installed in. Read-only. |
| `LEVEL` | The current schema-wide Logger level. Use `logger.set_level` to change. |
| `LOGGER_DEBUG` | Enable internal debug output (default `FALSE`). Commit the change, then run `logger_configure` as the owner to recompile Logger. See [recompilation precautions](#revalidating-an-installation). |
| `LOGGER_VERSION` | Current version of Logger. Read-only. |
| `ERROR_HISTORY` | Number of suppressed calls per session to write with the next error, 0 to 1000. Default: `0`, off. See [automatic error history](logger-api.md#automatic-error-history). |
| `PREF_BY_CLIENT_ID_EXPIRE_HOURS` | Default duration (in hours) for client-specific logging levels. Stored as a positive integer. Default: `12`. |
| `PLUGIN_FN_ERROR` | Procedure called after `logger.log_error` successfully writes the log row. Set to `NONE` to disable. See [accepted names and compile flags](plugins.md#configuration). |
| `PROTECT_ADMIN_PROCS` | Defaults to TRUE. Only the owner may change global settings or purge logs. Client overrides stay open to all package consumers. FALSE delegates administration to all package consumers except for plugin selection, which always requires the owner. |
| `PURGE_AFTER_DAYS` | Purge logs of `PURGE_MIN_LEVEL` and all more detailed levels after this many days. With the default minimum, ERROR, WARNING and INFORMATION stay. Stored as a positive integer. Default: `7`. |
| `PURGE_AFTER_DAYS_<LEVEL>` | Optional retention for a single level, for example `PURGE_AFTER_DAYS_ERROR`. Takes precedence over `PURGE_AFTER_DAYS`. See [level-specific preferences](logger-api.md#level-specific-preferences). |
| `PURGE_MIN_LEVEL` | Minimum level eligible for automatic purging. Default: `DEBUG`. |

### Preference visibility

Commit changes made with `set_pref` before relying on them. Level changes
through `set_level` commit independently. From 27.1.1, administrative checks
and the **Protect Admin Procedures** line in `logger.status` read the committed
setting independently of the caller's transaction. A pending change visible
to the writer through `get_pref` takes effect for administration only at commit.

**If any application sharing this installation uses SERIALIZABLE**, a cached
level, scope rule or preference can remain stale after a concurrent change, even
for other sessions using READ COMMITTED. We observed this with the PL/SQL function
result cache on Enterprise Edition 19.33 and 23.26.4 and Free 23.26.3.
The committed table value was correct. This affects cached reads, including
custom preferences. The administrative checks above bypass this cache.

If a change appears ineffective, compare the affected session's client ID
and effective level with the committed rows in `LOGGER_PREFS` and
`LOGGER_PREFS_BY_CLIENT_ID` in a fresh owner session. Let older transactions
finish before reapplying the intended setting through the API. Commit ordinary
preference changes and verify the outcome from another session. For a timed
client override, account for the remaining lifetime before setting it again.
Reconnecting a single client does not clear a shared cache entry.

### Oracle APEX

When Logger detects APEX, [`log_apex_items`](logger-api.md#log_apex_items)
can capture eligible session state in LOGGER_LOGS_APEX_ITEMS. Application
items must have SESSION_STATE_PROTECTION = N. Page items must be unrestricted,
unencrypted and on the supported control allowlist. Password, hidden, upload
and unknown controls are skipped. Explicitly exclude sensitive items with
`logger.exclude_apex_item` before capture. Exclusions belong to the database
session, and APEX requests share a pool of them. Set them in every request, for
example in the application's Initialization PL/SQL Code after
`logger.reset_session`, not once after login.

The [automatic error history](logger-api.md#automatic-error-history) covers page requests
without changes to the application, including errors that reach an error handling function.
In tests with APEX 26.1 and ORDS every request started with new package state, so no
error showed calls of another request. A job or script that opens several APEX sessions
with `apex_session.create_session` keeps its package state. Call `logger.reset_session`
before each one.

## Read the logs

Reading needs [separate access](installation.md#restrict-access-grants--synonyms).
Without synonyms prefix the owner, for example `logger_user.logger_logs`.

| Source | Content |
| --- | --- |
| `LOGGER_LOGS` | All entries. Logger writes [UTC](logger-api.md#timestamps) for new rows. |
| `LOGGER_LOGS_5_MIN`, `LOGGER_LOGS_60_MIN` | Entries of the last 5 or 60 minutes in the server's local time. |
| `LOGGER_LOGS_TERSE` | Entries of the last 5 minutes, `TEXT` cut to 200 characters. |
| `LOGGER_LOGS_APEX_ITEMS` | Item values stored by `log_apex_items`. `LOG_ID` refers to the entry. |

After an upgrade, views and purge treat all timestamps as UTC. Unconverted
3.1.1 rows can appear in the wrong time window or be purged early or late.
See [optional UTC conversion](upgrade.md#utc-timestamps-and-optional-conversion).

`LOGGER_LEVEL` 2 is an error, 4 a warning. See [all levels](logger-api.md#numeric).
For an error, `ERROR_CODE` holds the Oracle error number and `CALL_STACK` the error
stack and backtrace. If `TEXT` says `Text moved to EXTRA column`, read the message
in `EXTRA`. Entries with the same `REF_ID` belong together.

## Maintenance

With `CREATE JOB` the installer creates missing jobs enabled.
A new `LOGGER_PURGE_JOB` waits at least 24 hours from creation, then
runs at the first daily slot in the 01:00 hour in the job's time zone.
Check `NEXT_RUN_DATE` and review retention before that first run.
The delay applies only to newly created purge jobs. It does not delay a
manual `logger.purge` call or the hourly `LOGGER_UNSET_PREFS_BY_CLIENT`.
Upgrades and reinstalls preserve existing schedules and disabled jobs.
Check inherited schedules after upgrading from 3.1.1. Its client job can
still have `BYHOUR=1`, which restricts execution to the 01:00 hour.

`exec logger.status` reports each job as `ENABLED`, `DISABLED`, `NOT INSTALLED` or
`CONFLICT`. The last one means that the job does more than call Logger or calls the
Logger of another schema. Check its action yourself. Enabled jobs still need monitoring for failed runs.
To inspect actual schedules, run this query as the owner.

```sql
select job_name, enabled, repeat_interval, next_run_date
from user_scheduler_jobs
where job_name in ('LOGGER_PURGE_JOB', 'LOGGER_UNSET_PREFS_BY_CLIENT');
```

Without job privileges, installation skips missing jobs. For each missing
or disabled job, schedule the corresponding call externally as the owner.

```sql
exec logger.purge
exec logger.unset_client_level
```

Without cleanup, logs and expired override rows accumulate. Expired overrides
stop affecting logging at their deadline. Granting `CREATE JOB` later and rerunning `logger_install.sql`
creates missing jobs. Disable a job to keep it off across reinstalls.
Pause both jobs as the owner and enable them again later.

```sql
exec dbms_scheduler.disable('LOGGER_PURGE_JOB')
exec dbms_scheduler.disable('LOGGER_UNSET_PREFS_BY_CLIENT')
-- later
exec dbms_scheduler.enable('LOGGER_PURGE_JOB')
exec dbms_scheduler.enable('LOGGER_UNSET_PREFS_BY_CLIENT')
```

The default policy deletes DEBUG, TIMING, SYS_CONTEXT and APEX entries
older than seven days, measured from midnight UTC. ERROR, WARNING and
INFORMATION remain until you lower the minimum with
`logger.set_pref('LOGGER', 'PURGE_MIN_LEVEL', 'ERROR')` and commit. A level-specific retention
period takes precedence over the call's day count and the global fallback,
but cannot lower the minimum. Both `purge` and `purge_all` preserve PERMANENT.
See [PURGE](logger-api.md#purge) for examples and validation rules.

## Space and memory limits

If the tablespace is full, log calls return to the application and
`last_log_status` reports `INSERT_FAILED`. Add space before purging. A large
delete can itself need space and fail with ORA-01691.

Logger cannot contain every failure. With an exhausted shared pool on
23.26.4, ORA-04031 reached the client past every PL/SQL exception handler. A
plain insert without Logger behaved the same way. We regard this as an Oracle
bug, not yet confirmed by Oracle, and Logger has no workaround for it.

- Size the shared pool for the workload. With automatic SGA management, set
  `shared_pool_size` as a minimum. Use bind variables in application SQL.
- Handle ORA-04031 in the client. Many affected sessions remained usable.
- Install [current release updates](requirements.md#database-compatibility).

### Memory for log histories

`ERROR_HISTORY` and `begin_buffer` keep entries in the PGA of a dedicated server process. You control the
memory with the number of entries. Measured per session on Enterprise Edition 23.26.4
and Standard Edition 2 19.33, rounded:

| Entries | Short text | 120 bytes of text, two parameters | All fields at their limits |
| ---: | ---: | ---: | ---: |
| 64 | 42 KB | 53 KB | 223 KB |
| 100 | 65 KB | 82 KB | 349 KB |
| 500 | 248 KB | 333 KB | 1.6 MB |
| 1000 | 492 KB | 666 KB | 3.3 MB |

Multiply by the number of sessions that log. By calculation, 500 sessions with 100
typical entries need about 40 MB, and with 1000 entries at their limits about 1.6 GB. Oracle
allocates in larger steps, so the process memory can grow by somewhat more.

Memory stays constant once the history is full. After an error or a reset the session
reuses it, but the process does not necessarily return it to the operating system.
`buffer_snapshot` also creates a temporary CLOB. With 1000 entries at their limits, our ASCII
test produced about 2.9 million characters. Indentation makes snapshots of multiline messages longer.

## Storage of large values

`LOGGER_LOGS.EXTRA` and `LOGGER_LOGS_APEX_ITEMS.ITEM_VALUE` are CLOBs. Small
values stay in the row. Larger ones move to a separate LOB segment. With
AL32UTF8 and 8 KiB blocks this began at 1,985 ASCII characters. The boundary
depends on the database, so treat it as an observation and not as a limit.

New installations store both columns with `CACHE LOGGING`. An upgrade keeps
existing settings. OraOpenSource Logger 3.1.1 created these columns with the
database default, usually `NOCACHE`. Each call that stores a large value then
waits for a direct write. Check the current setting as the owner.

```sql
select table_name, column_name, securefile, cache, logging
from user_lobs
where table_name in ('LOGGER_LOGS', 'LOGGER_LOGS_APEX_ITEMS');
```

Consider the change if you often log long parameters or messages. It is DDL
and needs a short exclusive lock on the table. Run it in a quiet period.
Existing rows are not rewritten.

```sql
alter table logger_logs modify lob (extra) (cache logging);
alter table logger_logs_apex_items modify lob (item_value) (cache logging);
```

Cached values use the buffer cache and reach disk through the database
writer. Keep `NOCACHE` if the cache is already under pressure and Logger
stores many very large values. `modify lob (...) (nocache logging)` restores it.

## Revalidating an installation

Run validation in a fresh owner session during application downtime.
Recompiling Logger can discard state in sessions that already used it
(ORA-04068). Reconnect affected clients before resuming work.

`exec validate_logger` checks schema and index compatibility, runs
`logger_configure` to derive compile flags for the current database,
recompiles dependent objects and reports invalid Logger objects as well as
missing or disabled triggers. A regular reinstall restores a missing trigger.
From 27.1.1, objects that remain invalid after recompilation cause an error
that names them. Use `whenever sqlerror exit failure` in SQL*Plus deployment
scripts so the process reports failure to automation.

Before recompiling, validation reports missing regular installation
preferences by name (ORA-20041). The required LOGGER rows are
`LEVEL`, `INCLUDE_CALL_STACK`, `PROTECT_ADMIN_PROCS`, `PURGE_AFTER_DAYS`,
`PURGE_MIN_LEVEL`, `PREF_BY_CLIENT_ID_EXPIRE_HOURS`, `PLUGIN_FN_ERROR`,
`LOGGER_DEBUG`, `LOGGER_VERSION` and `INSTALL_SCHEMA`. Per-level retention
overrides and client overrides are optional.

Validation leaves missing settings untouched. Restore the intended values
before resuming application traffic. Use `set_level` for the global level
and `set_pref` followed by COMMIT for other writable preferences. Rerunning
the regular installer supplies defaults for missing rows, including
read-only metadata. Review retention and plugin settings after repair.
A fresh no-op installation does not seed these preferences.

## Data Pump

After importing the Logger schema into another database with Data Pump, run one
command in the imported schema.

```sql
exec validate_logger
```

Data Pump preserves source compilation settings. For example, an imported
package compiled with APEX can still reference APEX views on a target
without them. Recompiling with `reuse settings` preserves those stale
flags. Run `validate_logger` to derive the target settings instead.
Logger needs no application context to read preferences after import.
After an import into a differently named schema, `INSTALL_SCHEMA` keeps the
original name. The value is informational and Logger does not evaluate it.

---

[← Documentation](README.md) · [Back to top](#operations-guide) · [Plugins →](plugins.md)

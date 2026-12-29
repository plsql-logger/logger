[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Why upgrade from OraOpenSource Logger?

A busy log table tells you that inserts work. It tells you much less about
what happens when an exception handler runs out of space, a connection
moves to the next request or a diagnostic message contains formatting
tokens.

We reviewed every issue open at the time of the fork. Two examples show
what that means for existing applications. With more than 100 active timers,
Logger now caps indentation so it can keep timing without a buffer overflow.
For reports that rely on SCN,
the [upgrade preserves existing values](upgrade.md#legacy-scn-column).
New entries still leave SCN empty, as [ADR-0024](adr/ADR-PLSQL-LOGGER-0024-preserve-scn-without-capture.md) explains.

Here are checks you can make against your own application.

## When the exception in the log is the wrong one

A deeply nested failure can produce more error and backtrace text than
the original Logger's 4,000-byte buffer holds. If a handler suddenly reports
ORA-06502 inside Logger, check whether logging itself obscured the original
exception. The fork bounds the [combined stack](logger-api.md#log_error)
and stores the application error number separately in ERROR_CODE.

Check any alerts that parse TEXT. The original handler appended the Oracle
error stack to the supplied message. The fork keeps your message in TEXT
and the stack in CALL_STACK. Inside a handler, omitting the message uses
SQLERRM. A dashboard can now group by ERROR_CODE without parsing text.

## When log messages lose part of the input

A value supplied to `sprintf` can itself contain a placeholder. The original
formatter could replace that text again on a later pass. Try this read-only
query with package EXECUTE and the LOGGER synonym.

```sql
select logger.sprintf('input: %s1', 'value is %s2 here', 'unexpected') as message
from dual;
```

The fork returns `input: value is %s2 here`. If you see `unexpected` in the
result, the formatter interpreted part of the input as another instruction.

A similar loss can occur when code deletes a parameter from the middle of
a collection. Appending at COUNT + 1 can overwrite an occupied position.
The fork appends after the last index and skips holes during serialization.

## When timers disagree with the work

If setting TIMING leaves the effective level at DEBUG, the original
`set_level` has remapped the request. The fork accepts TIMING as a
threshold. Ordinary timer calls still check DEBUG and store TIMING
entries. Use an explicit [timer level](logger-api.md#timing-procedures)
to control both.

If later messages keep drifting to the right, look for a second start of
an active timer name. Restarting now replaces the start time without adding
another nesting level. One stop consumes the timer. Use distinct names for
recursive measurements. Elapsed time uses UTC so changing the session
offset mid-call does not add or subtract an hour.

## When a request inherits someone else's diagnostics

In a pool, the next request can reuse the same database session. Call
[`reset_session`](logger-api.md#session-reset) at request boundaries to
clear Logger's filters, timers, reference ID and diagnostic state. The
application still owns CLIENT_IDENTIFIER. Set or clear that identifier
when assigning the connection. Temporary overrides stop taking effect
at expiry even if the cleanup job has not run.

## When an expected row is missing

Read [session diagnostics](logger-api.md#logging-diagnostics) immediately
after the call. A skipped message and a failed insert both leave a null ID,
but their statuses differ. A failed plugin or APEX snapshot can leave a
valid main row. Verify the status before assuming that every detail was
captured. The reference ID can correlate related calls across sessions.

## Upgrade cost and compatibility

Existing positional calls keep their argument order. For example,
`logger.time_start('work', false)` suppresses the start row and the eighth
argument of `logger.ins_logger_logs` receives the ID. Review these operational
changes before replacing the package.

- On Standard Edition 2 and other installations without a PL/SQL function
  result cache, even suppressed calls can cost more because Logger reads
  preferences from tables. Review the [measurements on Oracle Free](upgrade.md#global-application-context)
  if your application logs frequently at disabled levels.
- Upgrades preserve existing LOB storage settings. New installations use
  `CACHE LOGGING` for `EXTRA` and APEX `ITEM_VALUE`. If you often log long
  messages or parameters, [check your LOB settings](operations.md#storage-of-large-values).
- New timestamps are UTC. Historical values remain untouched. Review
  [optional conversion](upgrade.md#utc-timestamps-and-optional-conversion)
  before relying on time-window views and purge cutoffs. Your own alerts must
  compare TIME_STAMP with `sys_extract_utc(systimestamp)`. With `systimestamp`
  they can miss new entries. Pass the same UTC value as second argument to
  `logger.date_text_format(time_stamp)`.
- Check [consumer privileges](installation.md#restrict-access-grants--synonyms).
  Logging, reading messages and reading APEX snapshots are separate grants.
  Existing read grants and the configured administration policy survive.
- Check [retention](logger-api.md#purge) before enabling scheduled cleanup.
  A category needs to meet the purge minimum even when it has its own age limit.
- Upgrades revoke UPDATE on LOGGER_PREFS and DELETE on LOGGER_LOGS from other
  users. Use the package to change preferences. If an archive job needs to
  delete log entries, grant DELETE again after the upgrade.
- In regular installations, direct INSERT and UPDATE on LOGGER_PREFS fail
  with ORA-20001 even for the owner. Use `logger.set_pref` and `logger.set_level` in scripts.
- If you added custom columns named REF_ID or ERROR_CODE to LOGGER_LOGS,
  rename them before upgrading. Logger now uses both names. In archive jobs,
  list columns explicitly instead of using `insert into archive select * from logger_logs`.
- A failed insert no longer raises an error in the application, for example when
  the tablespace is full. Check `logger.last_log_status` or monitor that new
  entries arrive.
- TEXT no longer contains the Oracle error stack. Read it from CALL_STACK and
  adjust [alerts that parse TEXT](#when-the-exception-in-the-log-is-the-wrong-one).
- UNIT_NAME now holds the full name, for example `APP.PKG_ORDERS.PROCESS`.
  Adjust queries that filter on it. The recent-log views list their columns in a
  new order, so avoid `select *` with fixed positions. They omit columns that you
  added to LOGGER_LOGS.
- Messages above 4,000 bytes always move to EXTRA, even if you widened TEXT.
- APEX snapshots store fewer items. See
  [LOG_APEX_ITEMS](logger-api.md#log_apex_items) for the rules.
- `purge` rejects zero, negative and fractional days.
- Test [plugins](plugins.md). They run in their own transaction and commit on
  success. By default a failure no longer reaches the caller. Logger still stores it as
  a second ERROR entry.

See [supported upgrades](upgrade.md#supported-upgrade-paths) for the
installation path, the [changelog](../CHANGELOG.md) for release details and
the [decision history](adr/history.md) for the rationale.

---

[← Documentation](README.md) · [Back to top](#why-upgrade-from-oraopensource-logger) · [Upgrade guide →](upgrade.md)

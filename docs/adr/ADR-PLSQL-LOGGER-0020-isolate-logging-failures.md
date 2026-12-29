[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0020: Isolate logging failures

Status: accepted

## Context

Logger is diagnostic infrastructure. A failed insert must not turn into an
application outage. Deployments can also configure a callback that runs after
an error is recorded, for example to send a notification. It needs the ID of
the stored row and must not call itself endlessly when it logs.

An application often calls Logger inside an Oracle exception handler. A failed
callback could replace the exception that the application wanted to re-raise.
A previous successful ID could survive a filtered procedure
call. APEX snapshot processing could run even after a failed insert.

## Options considered

- Propagate every logging failure or let each call site choose.
- Dispatch callbacks through a queue or run them in the caller's transaction.
- Commit the APEX snapshot and the main row together.
- Isolate persistence, callbacks and snapshots, with strict callback handling
  available per session.

## Decision

Compile the error plugin path only when a plugin is configured. Call the validated
standalone or package procedure synchronously after the `log_error` row is
committed, and pass it a Logger record. Enabling the first plugin takes effect
after `logger_configure`. From then on a changed name or `NONE` applies to the next error.

Start each logging attempt with a null ID. Contain internal filtering, formatting,
stack and persistence errors. Keep explicit validation and administration errors
visible. Argument evaluation and package loading happen outside this boundary.

The autonomous main insert owns its ID until commit. APEX runs the subsequent
text update and item insert together in a separate autonomous transaction.
Skip both without a main ID. Roll back both on failure and retain the main ID.

A nested log call can store its own row without starting the plugin again.
It exposes its own ID there. The ID of the main row is restored afterwards, also
when the callback fails. Execute the callback
in an autonomous transaction so its transaction control cannot affect caller
work. Commit on success and roll back pending changes on error. Keep the main
ID in either case. Opt into exception propagation with the session setting
`set_plugin_strict(true)`. Strict mode changes propagation only.

If a callback fails, attempt to store an additional ERROR row with the
plugin name, error and original ID, as in 3.1.1. This write bypasses the
plugin and leaves the main ID intact. A failed main insert produces
session diagnostics only.

Expose the latest result, internal SQLCODE and cumulative failure count through
package functions. Store no payload in these diagnostics. Keep the application's
SQLCODE separately in nullable ERROR_CODE and in the plugin record. A missing
error text defaults to SQLERRM inside a handler. Preserve explicit messages.

## Rationale

A caller handling an application error must be able to re-raise it even
if logging fails. The main row remains useful if a snapshot or callback
fails. The additional ERROR row makes a broken plugin visible to operators
even when callers ignore the session status. Retrying a failed main insert
could encounter the same storage problem.

A synchronous callback needs no queue. Its autonomous transaction protects
the caller's work. A separate error number lets readers group failures
without parsing localized stack text.

## Consequences

- A call can finish without storing a row. Check session diagnostics
  immediately and monitor storage. Even the additional ERROR insert can
  fail. `validate_logger` checks installation integrity.
- Callback latency contributes to `log_error` latency. The callback cannot
  see pending caller changes and may deadlock on resources held by the
  caller. Logger cannot undo explicit commits or external effects.
- Review plugins before upgrading. Reset strict mode before returning
  a connection to a pool.
- Readers may see the main row before its APEX items arrive.
- Historical rows retain null error codes. Adding a column affects
  positional inserts and consumers that assume a fixed `SELECT *` layout.

## Verification

- Requirement: `REQ-PLSQL-LOGGER-0006` in [Logger Requirements](../requirements.md)
- Architecture: [Log call](../architecture.md#log-call)
- Contract: `INS_LOGGER_LOGS` in [Logger API](../logger-api.md) and [Plugins](../plugins.md)
- Verification: `tests/sql/logger/test_failure_isolation.sql` and plugin paths in
  `tests/logger_regression_test.sql`
- Snapshot failure paths: `tests/sql/logger/test_apex_isolation.sql`.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0020-isolate-logging-failures)

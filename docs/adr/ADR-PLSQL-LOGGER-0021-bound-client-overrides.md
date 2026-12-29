[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0021: Bound client overrides and separate consumer privileges

Status: accepted

## Context

A client identifier labels a request. The application, or APEX on its behalf,
assigns it. As in 3.1.1, applications use overrides to debug a single session.
An override could stay active beyond its intended lifetime when cleanup was
disabled. The caller's own stack setting could also leak into the target.
Granting EXECUTE previously bundled access to all log rows, APEX values and
preferences.

## Options considered

- Reserve client overrides for the owner, or protect them with a separate setting.
- Let consumers change only their own identifier.
- Preserve the 3.1.1 ability to manage any client override and grant read
  access separately.
- Rely on scheduled cleanup for expiry or check the deadline on each lookup.

## Decision

- Default PROTECT_ADMIN_PROCS to TRUE when seeding a missing preference.
  Keep existing settings, including an explicit FALSE. In protected mode compare the session user with
  the definer of Logger. Apply that check to global settings and purge.
- Any caller with EXECUTE on LOGGER may set and remove client overrides for any
  identifier, as in 3.1.1. An override applies to all sessions with that
  identifier within one Logger installation and ends by itself, after 12 hours
  by default.
- Grant EXECUTE, log reads and APEX item reads independently. Administration
  stays with the owner in protected mode. Inventory direct grants before
  revoking legacy UPDATE on LOGGER_PREFS and DELETE on LOGGER_LOGS.
  Every regular installation revokes the UPDATE grant. Only an upgrade from 3.x revokes
  the DELETE grant, because a later one is a decision of the owner. The no-op installer
  leaves grants alone. Preserve existing read rights. Never infer read access from DML.
- Cache the client row with its expiry. On each lookup compare the deadline
  with SYSDATE outside the result cache, including on a cache hit. Use the
  global preference if the row is absent or expired. Use the result cache
  for global lookups as described in [ADR-0008](ADR-PLSQL-LOGGER-0008-cache-preferences-with-graceful-fallback.md). Missing
  stack arguments always take the current global value, including on update.
- Clear Logger request state through reset_session. Leave caller identity,
  transaction, preferences and stored overrides to their respective owners.
- Reserve plugin selection, `logger_configure` and `validate_logger` for the
  owner even when protection is disabled.

## Rationale

Restricting client overrides to the owner broke existing applications
with ORA-20000. Restoring their debugging workflow would have required
disabling protection for global settings and purge as well. A client
identifier is a label the caller can set. It cannot establish identity.
A separate preference would complicate upgrades. The callback runs with
the owner's privileges, so only the owner may select it.

Checking the cached deadline on every identified call enforces expiry
even without a cleanup job. The database DATE clock preserves compatibility
with stored deadlines.

## Consequences

- Consumers can raise another client's logging detail or set it to OFF.
  EXECUTE alone grants no read access. Separate installations are necessary
  when applications must have no influence on each other's logging.
- Disabling protection opens global settings and purge to every consumer.
  Audit upgrades that retain FALSE and review access to sensitive logs.
- Pools must call `reset_session` even after an aborted request. Logger
  rejects resets inside an active error callback to prevent recursion.
- The client override policy is settled. Reopen it only if an override
  exposes log data to a consumer without read grants or stays effective
  past expiry.

## Verification

- [Client levels](../logger-api.md#set-logging-level) and
  [access grants](../installation.md#restrict-access-grants--synonyms).
- `tests/logger_permissions_test.sql` and `tests/sql/logger/test_delegated_admin.sql`
  exercise the owner boundary. `tests/sql/logger/test_later_grants.sql`
  covers grants on reinstall.
- `tests/sql/logger/test_session.sql` covers session behavior.
  Measure client lookup cost with `tests/sql/logger/perf_client_level.sql`.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0021-bound-client-overrides-and-separate-consumer-privileges)

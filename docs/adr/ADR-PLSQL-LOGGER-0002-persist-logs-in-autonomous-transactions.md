[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0002: Persist logs in autonomous transactions

Status: accepted

## Context

Diagnostic evidence is most valuable when an application transaction fails.
Writing logs in the caller's transaction would remove that evidence on rollback
and would let Logger's commits affect application data. This record reconstructs
an established decision from the implementation and its durable contract.

## Options considered

- Write within the caller's transaction.
- Buffer records for asynchronous persistence outside the database session.
- Write and complete each log insert in an autonomous transaction.

## Decision

Logger persistence routines own an Oracle autonomous transaction and explicitly
commit successful writes or roll back failed writes. Maintenance routines define their own transaction boundaries.
Ordinary preference updates remain in the caller's transaction.
See [SET_PREF](../logger-api.md#set_pref) for the level change exception.

## Rationale

Autonomous transactions preserve failure evidence without committing the
caller's work and require no external queue or service.

## Consequences

- Log records survive rollback of the application transaction.
- Logger never commits application work.
- Log rows cannot atomically follow the success or failure of application work.
- Tests and callers must account for independently committed state.
- Autonomous calls add database transaction and redo overhead, making early
  level filtering important.

## Verification

- Requirements: `REQ-PLSQL-LOGGER-0001`, `QAS-PLSQL-LOGGER-0001`, and
  `QAS-PLSQL-LOGGER-0004` in [Logger Requirements](../requirements.md)
- Architecture component: `LOGGER` persistence path in
  [Logger Architecture](../architecture.md#6-runtime-view)
- Verification: `tests/logger_test.sql` and
  `tests/run-performance-tests.sh`

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0002-persist-logs-in-autonomous-transactions)

[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0013: Route preference writes through the API

Status: accepted

## Context

Global preferences affect filtering, security, retention, compilation, and
cached state. Direct table writes could bypass value validation, owner checks,
and preference-specific handling while still looking like valid configuration.

## Options considered

- Permit direct DML and require every caller to reproduce the invariants.
- Revoke DML only and trust the package API contract.
- Enforce the API boundary with grants plus a table trigger.

## Decision

In regular installations, route Logger preference inserts and updates through `logger.set_pref` and
`logger.set_level`. Omit consumer update grants and have `BIU_LOGGER_PREFS`
reject direct inserts and updates unless the package's session-private write guard is active.
Keep trigger-level normalization and validation as a
defense against invalid stored state.

## Rationale

The package owns authorization and preference-specific behavior, while the
trigger preserves the invariant even for privileged or legacy DML paths.

## Consequences

- The regular package guards writes even for callers with table privileges.
  The [no-op installer](../installation.md#no-op-option-for-production-environments)
  leaves grants intact and compiles an empty trigger body. Existing table
  privileges then determine who can write directly.
- The package and trigger share validation knowledge that must remain aligned.
- Install and migration scripts need controlled handling for existing data.
- `SCOPE_REVISION` is the exception. The trigger on LOGGER_SCOPE_LEVELS maintains it,
  so the owner can change it directly and is responsible for the effects.
- The trigger guards inserts and updates only. The API uses `logger.del_pref`
  for custom preferences, but an owner or separately privileged caller can
  still issue a direct delete and is responsible for its effects.

## Verification

- Requirements: configuration and administrative boundary in
  [Logger Requirements](../requirements.md)
- Architecture: [Configuration precedence and caching](../architecture.md#configuration-precedence-and-caching)
- Verification: preference and permission cases in `tests/logger_test.sql`,
  `tests/logger_regression_test.sql`, and `tests/logger_permissions_test.sql`

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0013-route-preference-writes-through-the-api)

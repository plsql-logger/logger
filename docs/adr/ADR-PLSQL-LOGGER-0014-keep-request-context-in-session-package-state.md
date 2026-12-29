[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0014: Keep request context in session package state

Status: accepted

## Context

Correlation IDs and temporary scope filters should apply to many calls without
adding parameters at every instrumentation site. They belong to one physical
Oracle session, but pooled connections may serve several logical requests.

## Options considered

- Require every log call to pass all request context explicitly.
- Persist request context in shared tables or Global Application Context.
- Keep lightweight request context in PL/SQL package state for the session.

## Decision

Keep the default reference ID, scope filters and active timers in the
`LOGGER` package state of each session. An explicit reference ID takes
precedence for a single call. Use [reset_session](../logger-api.md#session-reset)
to clear request state. The pool manages the client identifier separately.

## Rationale

Package state is directly available to normal and autonomous package calls,
requires no additional DML, and naturally isolates physical database sessions.

## Consequences

- Call sites remain compact and can inherit request context.
- State survives transaction commit and rollback.
- In connection pools, state also survives logical request boundaries. Call
  `reset_session` before returning a connection.
- The scope filter lists are private, so every change passes through the API.

## Verification

- Requirement: `REQ-PLSQL-LOGGER-0007` in
  [Logger Requirements](../requirements.md)
- Architecture: [Session-local request context](../architecture.md#session-local-request-context)
- Verification: reference-ID and scope-filter cases in `tests/logger_test.sql` and
  `tests/logger_regression_test.sql`

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0014-keep-request-context-in-session-package-state)

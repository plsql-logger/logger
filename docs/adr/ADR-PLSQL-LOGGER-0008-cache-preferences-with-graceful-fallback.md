[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0008: Cache preferences with graceful fallback

Status: accepted

## Context

Every instrumented call resolves a threshold. Logger previously copied
preferences into a shared Application Context and compiled a different
lookup path for owners without CREATE ANY CONTEXT. A context update could
outlive rollback, or retain an old value after commit.

## Options considered

- Keep the context and periodically check the table. This leaves stale
  decisions between checks and requires manual invalidation.
- Use the existing fallback everywhere. This repeats name conversion and
  preference normalization on each global gate.
- Cache the numeric global threshold and keep the client lookup separate.

## Decision

A parameterless result-cached function reads only
the LOGGER.LEVEL row and converts its value to a number. A missing row
returns the existing invalid-level sentinel. Client identity, scope filters
and expiry comparisons stay outside this function. Client expiry is described in
[ADR-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md). Read stack and plugin
preferences through the normal preference API. The `PROTECT_ADMIN_PROCS` check
and its display in `status` bypass the cache and read the committed row
in an autonomous transaction.

## Rationale

Caching the numeric threshold avoids repeated conversion on the global
path. Oracle tracks changes to the underlying table. Keeping client identity
and time outside the cached value lets the same lookup serve many sessions
without extending an override past its deadline. A direct query in the
caller's transaction would still use its older snapshot. Administration
is infrequent enough to pay for an independent read without adding a
query to ordinary logging.

## Consequences

- Pending preference writes can make reads slower. A disabled or bypassed
  result cache also increases lookup cost. Filtering still works.
- After a concurrent change, a SERIALIZABLE reader can leave a stale
  result for other sessions. See [preference visibility](../operations.md#preference-visibility).
  Session identity and application diagnostics still use Oracle's USERENV namespace.
- Validate imported packages to derive target compilation flags.
- Check both increases and decreases of the global threshold, including
  changes committed without the preference trigger.

## Verification

- Requirements: `REQ-PLSQL-LOGGER-0005` and `QAS-PLSQL-LOGGER-0004` in
  [Logger Requirements](../requirements.md)
- Architecture: [Configuration precedence and caching](../architecture.md#configuration-precedence-and-caching)
- Verification: `tests/test-level-visibility.sh`, the upgrade and restricted
  fresh-install suites, and `tests/sql/logger/perf_level_cache.sql`

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0008-cache-preferences-with-graceful-fallback)

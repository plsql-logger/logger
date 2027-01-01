[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0026: Set levels per scope

Status: accepted

## Context

The global level affects every caller and a client override needs a known
identifier. Operators also want DEBUG for one module, or less output from a
noisy one, in all sessions and without changing the application. Patrick
Barel and Milco Numan proposed a level per scope.

## Options considered

- Let a scope rule override a client level, or the other way round.
- Match LIKE patterns, or a scope with everything below it.
- Remove expired rules with a job, or check the expiry on each lookup.
- Query the table on every call, read the rules through the result cache, load
  them once per session, or reload them when a revision number changes.

## Decision

- Session filters come first, then an active client override, the longest
  matching scope rule and the global level. OFF is a level like any other.
- A rule covers its scope and everything below it at a point. It has no wildcards.
- Protect changes like the global level. See [ADR-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md).
- The caller must state the lifetime. NULL keeps a rule until it is removed.
  Store the expiry in UTC and compare it outside the result cache.
- Allow 32 active rules. The next change removes expired ones.
- Keep the rules in session memory. A trigger on LOGGER_SCOPE_LEVELS stores
  a new revision on the LEVEL row of LOGGER_PREFS, or 0 without rules. Logger
  reads it together with the global level and reloads the rules when it differs.
- Take the revision from LOGGER_LOGS_SEQ. A counter could return the same number for
  other rules after a rollback.

## Rationale

An override for one client is the more deliberate request, for example to
follow a single user while a module is throttled. Boundaries at a point keep
`orders` from matching `orders2` and make the longest rule unambiguous.
A mandatory lifetime makes forgotten DEBUG rules unlikely.

Every call reads the global level anyway, so the revision costs callers without
rules almost nothing, even without a result cache. A change still reaches running
sessions at once. That matters most when DEBUG has to go off again.

## Consequences

- Without rules, a suppressed call took up to 5% longer than in 27.1.0 on Enterprise
  Edition and Standard Edition 2 19.33. With only expired rules left in the table it
  was up to 14% or 0.4 µs with the result cache and 7% or 1 µs without.
- Expiry does not change the revision. A session reloads once after it matched an
  expired rule. Until then other scopes keep the cost of active rules.
- One change of the rules takes about 0.8 ms instead of 0.45 ms.
- A DEBUG rule also enables helpers such as `log_userenv` for that scope.
- Direct DML on LOGGER_SCOPE_LEVELS bypasses the checks. Beyond 32 rows Logger
  uses those that expire last. Until it ends, it locks the LEVEL row and blocks
  `set_level`.
- TRUNCATE, FLASHBACK TABLE and a disabled trigger leave the revision unchanged.
  `validate_logger` renews it and reports a missing, disabled or invalid trigger.
- Rules need the LEVEL row. Without it none applies and new ones are rejected.
- A change of the rules also invalidates the cached preferences and uses one log ID.

## Verification

- [Levels per scope](../logger-api.md#set_scope_level).
- `tests/sql/logger/test_scope_levels.sql` covers precedence, expiry, limits,
  linguistic settings, rollback and the buffer. `tests/test-install-guards.sh`
  checks the table definition, the trigger and the repair of the revision.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0026-set-levels-per-scope)

[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0015: Preserve compiler settings and report scenario failures

Status: accepted

## Context

The schema and administrator runners aggregate multiple checks. Bash suppresses
`errexit` inside a function used as the left operand of `||`. When setup used
two clients, a successful second invocation could hide a failed first one.
Conversely an unguarded failure in a probe could terminate the runner before
it wrote the result file. Either outcome obscures the first actionable error.

Oracle replaces the whole conditional compilation flag list when a compile
statement specifies it. Recompiling with only `LOGGER_DEBUG:FALSE` after a
debug test loses the APEX and plugin choices made by
`logger_configure`. The test order used to hide this because debug ran last.

## Options considered

- Stop the entire process on the first failure. This loses the scenario
  summary and may skip cleanup.
- Reinstall after each probe. This resets more state than the probe changed,
  can conceal defects and increases test time.
- Check SQL boundaries explicitly, capture the installed settings and
  restore them after the probe. This requires extra client calls.

## Decision

Stop dependent setup on the first SQL failure. Count a
failed probe once at the point that has diagnostic context. Skip dependent
checks, allow cleanup and report a failing final status. A failed row-count query
cannot be interpreted as a successful performance measurement.

For the installations produced by `logger_configure`, specification and body
share one list of boolean flags. Read it from the body, reject unusable
output before DDL and change only the debug flag. Explicitly set optimization
level 3 in the stack probe because `REUSE SETTINGS` can retain the old level.
Attempt restoration even if compilation or a probe fails. The validation test
deliberately damages settings so that `validate_logger` itself must repair them. No-op generation operates in
a disposable build schema whose package is subsequently uninstalled.

## Rationale

An explicit check at each SQL boundary preserves the first useful error
even when Bash disables automatic exit. Restoring the captured flags
keeps one probe from changing the conditions of the next.

## Consequences

Extra client calls are part of the test cost. A failed initial installation
remains available for inspection. Report restoration failures separately
so a successful probe cannot hide a damaged test environment.

## Verification

Run `tests/schema-runner-contract-test.sh` to inject first-call failures and
check skipped SQL, failure counts, cleanup and restore arguments. It mocks
the client. On Oracle, compare both LOGGER objects in
`USER_PLSQL_OBJECT_SETTINGS` before and after each probe in upgraded
and restricted fresh schemas. The debug script also checks both objects are valid
and carry the requested flags. See [ADR-0003](ADR-PLSQL-LOGGER-0003-use-conditional-compilation-for-deployment-variants.md) and [ADR-0011](ADR-PLSQL-LOGGER-0011-keep-build-and-test-cores-provider-independent.md).

Recorded on 2026-12-20.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0015-preserve-compiler-settings-and-report-scenario-failures)

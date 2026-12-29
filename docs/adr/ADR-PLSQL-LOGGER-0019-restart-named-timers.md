[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0019: Restart an active timer in place

Status: accepted

## Context

The 3.1.1 API identifies a timer by name. A second start overwrote the
timestamp but incremented an independent nesting counter. A single stop
removed the only timestamp, leaving later log messages indented.

## Options considered

- Keep a stack for each name. This permits recursion but requires callers
  to stop each repeated start and keeps each abandoned timestamp in memory.
- Ignore a second start. This measures from the first start and changes the
  interval seen by existing callers.
- Replace the start timestamp and derive depth from active names.

## Decision

A repeated start replaces the timestamp for that name. One stop consumes
the timer. Derive indentation from the number of active timers. When a
change in session collation makes two names equal, keep the latest start
when rebuilding the name index.

## Rationale

Restarting preserves the interval seen by 3.1.1 callers. Counting active
timers removes the independent counter that could drift after a restart
or a suppressed stop.

## Consequences

Recursive callers who need separate intervals must use distinct names.
The number of active names describes nesting only when callers stop
timers in reverse order.

## Verification

`tests/logger_runtime_test.sql` bounds the interval against a timestamp
taken just before the restart and checks nested and subsequent log text,
a suppressed stop, a second stop and reset.
`tests/logger_regression_test.sql` covers names that become equal and
verifies that a merged timer leaves no active entry. See [ADR-0018](ADR-PLSQL-LOGGER-0018-use-utc-for-timers.md).

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0019-restart-an-active-timer-in-place)

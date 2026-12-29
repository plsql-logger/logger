[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0018: Measure named timers in UTC

Status: accepted

## Context

The 3.1.1 timer API stores the start timestamp in package state. Subtracting
two local timestamps counts any change in the session's UTC offset as part
of the duration. A timer spanning a one-hour daylight-saving transition can
therefore report an extra hour or even a negative interval. Converting
historical log rows cannot repair a duration already calculated this way.

## Options considered

- Keep local timestamps and require the offset to stay fixed throughout a
  measurement. This is impractical for named zones with seasonal changes.
- Use DBMS_UTILITY.GET_TIME. Its centisecond resolution and counter wrap
  would change precision and require additional arithmetic.
- Sample the database clock in UTC at start and stop. This preserves the
  existing timestamp array and interval-based formatting.

## Decision

Sample `SYS_EXTRACT_UTC(SYSTIMESTAMP)` at both ends. The stop functions
share elapsed-time calculation and timer removal. The logging procedure
formats the interval when it emits a row and removes the timer even if
logging is suppressed. Keep the 3.1.1 signatures, default threshold,
stored level and session lifetime.

## Rationale

Subtracting two UTC timestamps removes changes in the session offset
from the measured interval while preserving timestamp precision.

## Consequences

Adjustments to the underlying system clock can still affect elapsed time.
Package replacement can invalidate session state,
so end active timers before an upgrade and start new ones after reconnecting.
There is no timer data migration.

## Verification

`tests/logger_runtime_test.sql` changes the session offset in both directions
between start and stop. It checks all four public stop paths and restores
the original zone. `tests/logger_test.sql` covers normal elapsed time,
level gating and reset. See [ADR-0014](ADR-PLSQL-LOGGER-0014-keep-request-context-in-session-package-state.md).

Recorded on 2026-12-20. Extends [ADR-0007](ADR-PLSQL-LOGGER-0007-store-log-timestamps-in-utc.md) to session timers.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0018-measure-named-timers-in-utc)

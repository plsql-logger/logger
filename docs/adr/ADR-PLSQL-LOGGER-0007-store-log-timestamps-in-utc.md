[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0007: Store log timestamps in UTC

Status: accepted

## Context

OraOpenSource 3.1.1 stored the database host's local time in a plain
`TIMESTAMP`. The value carries no offset. Repeated local times during a
clock change are ambiguous, and the original zone cannot be inferred
from the row.

## Options considered

- Continue storing server-local timestamps.
- Store timestamps with a time-zone component.
- Store canonical UTC timestamps and localize only in presentation views.

## Decision

Write new rows with `SYS_EXTRACT_UTC(SYSTIMESTAMP)`. Leave existing
timestamps unchanged unless the operator chooses the
[optional conversion](../upgrade.md#utc-timestamps-and-optional-conversion).

The 5- and 60-minute views display `TIME_STAMP` using the current offset
of the database server. They return the original value as `TIME_STAMP_UTC`.

## Rationale

UTC gives new events a common basis for comparison. Server-local display
preserves the 3.1.1 convention. `DBTIMEZONE` can differ from the host zone
and often represents a fixed offset. Only the operator can confirm the
source zone of historical data.

## Consequences

- The choice of server time for the recent-log views is settled. It keeps
  the 3.1.1 display convention and follows the same clock as SYSDATE by default.
- Direct SQL consumers must distinguish new UTC values from unconverted history.
- The views and purge treat every row as UTC. Unconverted local timestamps
  can shift the display and move rows across a filter or purge boundary.
- After an offset change, recent rows written under the previous offset
  can display an incorrect local time. The stored value remains unchanged.

## Verification

- Constraint and compatibility policy: [Logger Requirements](../requirements.md)
- Architecture: [Time](../architecture.md#time)
- Verification: UTC writes, history preservation and optional conversion in
  `tests/run-tests-against-db.sh`

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0007-store-log-timestamps-in-utc)

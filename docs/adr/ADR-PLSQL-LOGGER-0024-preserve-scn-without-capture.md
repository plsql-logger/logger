[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0024: Preserve historical SCNs without collecting new ones

Status: accepted

## Context

In OraOpenSource Logger 3.1.1, `status` could report that system change
number (SCN) capture was enabled while `ins_logger_logs` always inserted
NULL. Existing reports can still reference the column and older rows
can contain values.

## Options considered

- Read the current SCN on each insert when Flashback access is available.
- Drop the column and remove it from the recent-log views.
- Preserve the column and its contents while retiring the capture flag.

## Decision

Keep `LOGGER_LOGS.SCN` as a nullable `NUMBER` on fresh installs and
upgrades. Keep it visible in `LOGGER_LOGS_5_MIN` and `LOGGER_LOGS_60_MIN`.
Logger omits SCN on insert and no longer probes for Flashback access.

## Rationale

Collecting an SCN would add a database call to each logged event and
make the result depend on deployment privileges. Dropping the column
would break queries and discard stored values. Keeping it nullable
preserves the write behavior of 3.1.1 and lets reports read older data.

## Consequences

Reports that filter on `SCN IS NOT NULL` will exclude new Logger entries.
If a previous installation already discarded the column, the
[installer restores an empty column](../upgrade.md#legacy-scn-column).

## Verification

`tests/run-tests-against-db.sh` checks the column type, nullability and
a newly logged row. `tests/sql/logger/check_legacy_history.sql` verifies
that an upgrade preserves both a recorded SCN and a NULL.
`tests/logger_regression_test.sql` queries SCN in both recent-log views.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0024-preserve-historical-scns-without-collecting-new-ones)

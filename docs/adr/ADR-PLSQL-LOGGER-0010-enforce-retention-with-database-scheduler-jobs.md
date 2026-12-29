[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0010: Enforce retention with database scheduler jobs

Status: accepted

## Context

Persistent diagnostics require a bounded data lifecycle. Different log levels
have different operational value, and a single large delete can create an
unnecessarily large transaction. Expiring client overrides also need removal
without relying on application sessions.

## Options considered

- Leave all cleanup to an external operator or application.
- Partition the log table and retire partitions on a fixed schedule.
- Install database jobs that invoke preference-driven package maintenance.

## Decision

From 27.1.0, install missing `DBMS_SCHEDULER` jobs enabled when the owner has
`CREATE JOB`. Keep existing job definitions on upgrade. Set the first eligible
time for a new purge job to 24 hours after creation. Use the first daily
slot in the 01:00 hour at or after that time. The default purge job
deletes logs daily using global and optional per-level retention values,
the minimum-level gate, UTC day boundaries, and a commit after each affected
level. The client job removes expired client preferences hourly. Permanent
entries are outside normal purge behavior.

## Rationale

Optional scheduling lets restricted owners delegate maintenance to an external
scheduler. Per-level deletes support distinct policies and limit each transaction
to one category without requiring table partitioning. A full day gives
operators time to review retention even during a late deployment. Waiting
only until the next calendar day could leave little more than an hour.

## Consequences

- In the absence of either job, operators must schedule its procedure externally.
- Like 3.1.1, the installer creates a missing job enabled. Disable a job instead of
  removing it to keep the history. If it is already missing,
  [create it disabled before upgrading](../upgrade.md#upgrade-steps).
- Operators must monitor scheduler health and storage growth.
- Operators can change retention through preferences.
- Per-level commits mean one purge invocation is not atomic across all levels.
- Large installations may still need a future partitioning decision.

## Verification

- Requirement: `REQ-PLSQL-LOGGER-0004` in
  [Logger Requirements](../requirements.md)
- Architecture: [Maintenance](../architecture.md#maintenance)
- Verification: purge behavior in `tests/logger_test.sql` and job installation in
  `tests/test-optional-jobs.sh` against `source/jobs/`

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0010-enforce-retention-with-database-scheduler-jobs)

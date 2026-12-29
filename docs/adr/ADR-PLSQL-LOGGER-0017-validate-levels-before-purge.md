[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0017: Validate levels before logging and purge

Status: accepted

## Context

The public 3.1.1 name converter returns -1 for an unknown name. Comparing
that sentinel with a configured threshold let a typo pass the logging gate.
The same comparison in purge made every non-permanent category eligible,
including old errors. A NULL fallback could never catch -1. Numeric calls
also allowed undefined values between the level constants.

Purge commits per level. If a later category has a malformed retention
period, validating it only when deleting that category can leave earlier
categories already committed.

## Options considered

- Change the public converter to raise or return NULL. That changes the
  contract for callers using the 3.1.1 sentinel.
- Substitute DEBUG for an invalid purge level. A typo could still delete
  records outside the operator's intended policy.
- Keep the converter contract and enforce the appropriate behavior at
  each call site. Resolve the cutoffs before deleting any row.

## Decision

Keep the public signatures and exact uppercase
converter. Trim surrounding spaces and normalize case in the logging gate,
level setters and purge. Store canonical LOGGER level preferences. Leave
custom values alone. Embedded spaces are invalid. Keep numeric constants
and the existing SYS_CONTEXT and APEX remapping in set_level.

An invalid or NULL logging gate returns FALSE before reading session
context. Configuration errors raise an exception. Both purge overloads
validate the effective numeric threshold. NULL text selects the configured
minimum. A missing or invalid preference or an explicit numeric NULL fails
the operation. OFF and PERMANENT are recognized thresholds. Even then the
purge plan contains no PERMANENT category.

Require positive whole days for direct retention arguments. Existing
preference setters still round positive decimals up. For each eligible
category, use its own setting first, then the call argument, then the
global default. A shorter retention setting cannot bypass the minimum.
Read the minimum and retention preferences in one query inside the
autonomous purge transaction. Both overloads use the same committed
snapshot, even if the caller has pending edits or a concurrent writer
commits while Logger plans the purge. Compute all eligible cutoffs against
the same UTC midnight before DML.
The no-op variant continues to ignore purge calls.

## Rationale

The sentinel is part of the public API. A logging gate can safely skip
an unknown level, while a purge must stop before it deletes anything.
Planning from one committed snapshot prevents a concurrent change from
combining a threshold and a retention period that never applied together.

## Consequences

Review scripts passing zero, negative or fractional days and stored
settings inherited from older installations. Invalid settings can stop
scheduled maintenance until corrected. Keep monitoring job failures.
The additional plan contains at most seven timestamps. Per-level commits
remain, so a runtime database failure can still leave partial work.

## Verification

The owner test in `tests/sql/logger/test_level_purge.sql` exercises both
overloads and corrupt stored values, including an invalid DEBUG period
after an eligible ERROR. It checks row preservation, the exact UTC cutoff,
retention precedence and permanent entries. Run it after upgrade and in
a restricted fresh schema. The permissions suite uses a valid day count
and checks the actual authorization error. The no-op suite covers both
overloads.

Recorded on 2026-12-20. Refines [ADR-0010](ADR-PLSQL-LOGGER-0010-enforce-retention-with-database-scheduler-jobs.md) and [ADR-0013](ADR-PLSQL-LOGGER-0013-route-preference-writes-through-the-api.md).

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0017-validate-levels-before-logging-and-purge)

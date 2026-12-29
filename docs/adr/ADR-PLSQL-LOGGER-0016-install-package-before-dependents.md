[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0016: Install LOGGER before its dependents

Status: accepted

## Context

The preference trigger calls `logger.can_update_logger_prefs`. A 3.1.1 package
lacks that function. The previous installer called it as a probe, interpreted
any exception as a missing API and replaced the installed specification and
body with placeholders. A failure during subsequent table work could leave
the owner without the original Logger API. The terse view also used to be
created invalid until the real package supplied `date_text_format`.

Oracle commits DDL independently. The old primary key test counted columns
other than PREF_NAME. Both a single-column key and a missing key returned
zero. A retry between DROP and ADD therefore attempted a second DROP.

## Options considered

- Narrow the probe to a dictionary lookup. This still requires a temporary
  dependency or an invalid trigger when upgrading from 3.1.1.
- Keep a stub only for empty schemas. This introduces separate installation
  orders and still requires the upgrade to resolve the trigger dependency.
- Use one dependency order and inspect the actual key before changing it.

## Decision

Both installers prepare tables, then install the real
package for the selected variant, then create the two triggers and the terse
view. The normal installer still validates after configuring compiler flags.
The preference trigger remains absent during migration DML.

Fresh schemas create the composite key directly. For LOGGER_PREFS_PK, use
the ordered columns reported by the dictionary before merging preferences.

| Observed state | Action |
| --- | --- |
| PREF_NAME alone | Drop this legacy key and create the composite key. |
| Missing | Create the composite key directly. |
| PREF_TYPE, PREF_NAME | Keep it in place. |
| Other columns under that primary key name | Stop and report the unexpected shape. |

## Rationale

The real package satisfies both dependencies without a temporary API.
Checking the ordered key columns distinguishes an interrupted migration
from a completed one, so a retry can safely resume at the missing step.

## Consequences

An interruption before package deployment leaves its original source intact.
Other DDL may still invalidate objects and the preference trigger may be
absent. Keep clients offline and rerun the installer before resuming writes.
There is no transactional rollback guarantee. Do not silently discard
duplicate preference rows if adding the key fails.

## Verification

`tests/schema-runner-contract-test.sh` checks both assembled scripts. The Oracle test
`tests/test-pref-migration.sh` stops before the real package, compares the
legacy source, then runs the full upgrade. The completed 3.1.1 fixture
already has the composite key, so the test separately constructs the old
key and the state immediately after DROP. It also checks fresh and no-op
objects, repeated installation, custom preferences and enforcement of the
write guard.

Recorded on 2026-12-20. Refines [ADR-0005](ADR-PLSQL-LOGGER-0005-use-rerunnable-state-aware-installation.md) and [ADR-0013](ADR-PLSQL-LOGGER-0013-route-preference-writes-through-the-api.md).

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0016-install-logger-before-its-dependents)

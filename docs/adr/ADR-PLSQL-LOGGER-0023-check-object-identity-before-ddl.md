[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0023: Check object identity before DDL

Status: accepted

## Context

Oracle commits around DDL. Once an installer replaces a package, drops a
trigger or changes an account, a later error cannot undo that work. A name
can belong to an unrelated object even in the correct schema. The same
problem occurs when cleaning up disposable databases by name.

## Options considered

- Trust object names and try to repair unexpected definitions automatically.
- Require a registry of installed objects or additional DBA dictionary access.
- Compare visible metadata with supported definitions before changing objects.

## Decision

Require a direct owner login for installation, upgrade and removal. Build
standalone scripts with a shared dictionary preflight. Compare core columns,
keys, checks, trigger targets and source markers to known Logger shapes.
Compare Scheduler actions only before removal, because installation never
changes an existing job. Accept the original 3.1.1 definitions and specific
interrupted migrations. Run stricter checks in validate_logger. Keep optional
jobs optional and exclude physical index requirements from the no-op build.

Check extra user columns on all four tables before installation and
validation. Include invisible columns. Reject mandatory ordinary columns
with no default or a literal NULL or empty string. Leave generated columns
to Oracle. This insert requirement does not apply to removal.

Accept equivalent visible, valid, nonunique B-tree indexes in column order,
also under other names or with further columns at the end. Reject conflicting
canonical names. Preserve compatible sequence settings. On a regular
installation, probe NEXTVAL for populated tables. On RAC, a local cached
value may be below the highest ID, so accept it when LAST_NUMBER exceeds
that ID.
Never reseed automatically. Never use CASCADE CONSTRAINTS to uninstall.
Leave application contexts outside the installer and uninstaller. Neither
script changes context bindings or revokes context privileges. For the
separate migration of table grants, see [ADR-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md).

Keep credential and quota changes in CREATE USER. Stop the SQL client on
failure. Validate grantee syntax, reject PUBLIC and check the whole reader
object set before granting access. Resolve user and role existence through
Oracle GRANT because the owner may lack access to DBA_ROLES.

On the test host, check labels before cleanup and use the IDs returned by
successful creates for rollback so a concurrent creator keeps its resources.

## Rationale

Names alone cannot distinguish a Logger object from a collision. A registry
or extra DBA grants would complicate direct upgrades and restricted
installations. Accepting known compatible shapes preserves supported
customizations. Rejecting an unknown shape lets the owner resolve the
conflict before the installer tries to repair an unrelated object.

## Consequences

- Shape and source markers cannot prove provenance. A compatible sequence
  without visible outside dependencies is assumed to belong to its Logger
  table. Probing a sequence can leave a gap.
- Static checks can reject custom definitions, miss dynamic references or
  race with concurrent DDL. Use a maintenance window and inspect conflicts.
- DDL may already have committed when an individual grant fails. Leave the
  evidence in place for the operator.

## Verification

- [Installation checks](../installation.md#before-running-a-script) and
  [focused installation guards](../../tests/README.md#focused-installation-guards).
- `tests/test-install-guards.sh` exercises incompatible objects.
  `tests/test-upgrade-compat.sh` checks supported legacy schemas.
- `tests/oracle-container-contract-test.sh` checks disposable container ownership.
- The RAC sequence fallback has not been tested on a cluster.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0023-check-object-identity-before-ddl)

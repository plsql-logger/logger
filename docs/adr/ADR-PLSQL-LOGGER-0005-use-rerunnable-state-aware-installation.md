[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0005: Use rerunnable, state-aware installation

Status: accepted

## Context

Logger supports fresh installation and direct upgrades from OraOpenSource 3.1.1. Database
DDL commits implicitly, so a failed upgrade cannot generally be rolled back as
one transaction and may leave partially evolved schema state. This record
reconstructs the established installation and migration strategy.

## Options considered

- Provide only fresh installation and require manual data migration.
- Maintain a linear chain of version-specific migration entry points.
- Use one rerunnable installer that advances the schema from observed state.

## Decision

Build a regular installer whose component scripts inspect Oracle
dictionary state and apply only the required forward changes. Make multi-step
schema transformations explicitly restartable. For the regular package, run
`validate_logger`, which derives target-environment flags, recompiles objects,
and fails if Logger objects remain invalid.

## Rationale

State-aware scripts match Oracle's implicit DDL commits and give operators one
entry point that can recover from an interrupted forward migration.

## Consequences

- Operators use the same entry point for installation and supported upgrades.
- After resolving the cause of an interruption, rerun the installer.
- Migration steps need durable, observable state and must tolerate already
  applied DDL.
- Supported upgrade paths require integration tests against representative
  legacy schemas.
- There is no automatic downgrade. Plan [recovery](../upgrade.md#return-to-311) before starting.

## Verification

- Requirements: `QAS-PLSQL-LOGGER-0002` and the compatibility policy in
  [Logger Requirements](../requirements.md)
- Architecture: [Compatibility and schema evolution](../architecture.md#compatibility-and-schema-evolution)
- Verification: upgrade and reinstall scenarios in
  `tests/run-tests-against-db.sh`
- Related decisions: [ADR-0016](ADR-PLSQL-LOGGER-0016-install-package-before-dependents.md) and [ADR-0023](ADR-PLSQL-LOGGER-0023-check-object-identity-before-ddl.md).

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0005-use-rerunnable-state-aware-installation)

[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0004: Deploy one owning schema with optional consumers

Status: accepted

## Context

Applications need a simple PL/SQL API, while operators may want Logger objects,
data, privileges, and lifecycle separated from application schemas. Installing a
complete independent copy for every consumer duplicates state and maintenance.
This record reconstructs the established deployment model.

## Options considered

- Install an independent Logger copy in each application schema.
- Expose Logger through a separate network service.
- Install one owning schema and grant database-local consumers access.

## Decision

Install Logger and its tables, optional jobs, views, and package into one owning schema.
Allow other schemas to consume that installation through explicit grants and
optional synonyms. Permit the owning account to be locked after access is provisioned.

## Rationale

An owning schema uses Oracle's native privilege model, centralizes maintenance,
and preserves the direct PL/SQL call model without introducing a service dependency.

## Consequences

- Multiple applications can share configuration, maintenance, and log storage.
- Grants make the security boundary explicit.
- The owner schema remains the unit of upgrade and operational responsibility.
- Shared storage and configuration require deliberate retention, access, and
  client-identifier policies.
- Every consumer can set temporary client levels. Execute and read privileges are
  granted separately, see [ADR-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md).

## Verification

- Requirements: `REQ-PLSQL-LOGGER-0003`, `REQ-PLSQL-LOGGER-0004`, and
  `QAS-PLSQL-LOGGER-0005` in [Logger Requirements](../requirements.md)
- Architecture: [Context and scope](../architecture.md#3-context-and-scope) and
  [deployment view](../architecture.md#7-deployment-view)
- Verification: `tests/logger_consumer_test.sql` and
  `tests/logger_permissions_test.sql`

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0004-deploy-one-owning-schema-with-optional-consumers)

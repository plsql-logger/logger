[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0011: Keep build and test cores provider-independent

Status: accepted

## Context

Logger artifacts must be validated against a real Oracle database. Developers
may use an existing database or disposable local infrastructure, while concrete
Oracle/APEX container images are supplied by Oracle
and change independently of Logger.

## Options considered

- Hard-code one public container image and lifecycle into every build and test runner.
- Require an externally managed database for every workflow.
- Keep core runners connection-string based and add optional provider wrappers.

## Decision

Make `build/build.sh`, `tests/run-tests.sh`, and the underlying database runners
consume connections without managing containers. Keep fresh-database wrappers
optional and start Oracle's official Free and ADB Free images directly with
Podman through `tests/lib/oracle_container.sh`.

## Rationale

This preserves a portable core contract and keeps convenience workflows usable
from this repository alone. Image creation and database initialization remain
owned by Oracle. Logger manages only disposable container lifecycle.

## Consequences

- Build and test cores work with any compatible existing Oracle environment.
- Fresh wrappers require Podman, Oracle images, and the documented host tools.
- Logger owns a small shared start, readiness, reuse, and cleanup helper.
- Oracle images supply database initialization. ADB Free also supplies APEX.
- Provider compatibility must be validated at the wrapper boundary.
- With an existing compatible database, the project remains buildable and
  testable without Podman or a companion project.

## Verification

- Constraint: [Logger Requirements](../requirements.md#constraints-and-assumptions)
- Architecture: [Deployment view](../architecture.md#7-deployment-view)
- Verification: `tests/container-agnostic-contract-test.sh`,
  `tests/image-result-contract-test.sh`, and `tests/run-build-tests.sh`
- Container lifecycle revised on 2026-10-14.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0011-keep-build-and-test-cores-provider-independent)

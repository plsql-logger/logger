[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0003: Use conditional compilation for deployment variants

Status: accepted

## Context

Logger must support optional APEX integration, configurable plugins, internal debugging, and a no-op implementation
without exposing incompatible package APIs or leaving invalid static references.
This record reconstructs an established decision from the build and runtime design.

## Options considered

- Maintain independent package sources for every deployment variant.
- Resolve every optional integration dynamically at runtime.
- Select implementation paths through Oracle conditional compilation.

## Decision

Use Oracle `PLSQL_CCFLAGS` to select implementation paths while keeping the
application API stable. Debug builds also expose internal helpers. `logger_configure` derives flags from the target
database and preferences and recompiles the package. Generate the no-op artifact from the same sources.

## Rationale

Conditional compilation keeps one public API and source base while allowing
Oracle to compile out unavailable static dependencies and no-op side effects.

## Consequences

- One source base supports several target environments and compatible artifacts.
- Optional APEX references are absent where APEX is unavailable.
- Installed package bodies are environment-specific and must be reconfigured
  after Data Pump import or material environment changes.
- Every public API addition must also compile and behave safely in the no-op build.
- Build and integration tests must cover the distinct compilation variants.

## Verification

- Requirements: `REQ-PLSQL-LOGGER-0005` and `QAS-PLSQL-LOGGER-0003` in
  [Logger Requirements](../requirements.md)
- Architecture: [Solution strategy](../architecture.md#4-solution-strategy) and
  [deployment view](../architecture.md#7-deployment-view)
- Verification: `tests/run-build-tests.sh`, `tests/run-tests-against-db.sh`,
  and the no-op/debug test suites

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0003-use-conditional-compilation-for-deployment-variants)

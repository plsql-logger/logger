[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0001: Record architecture with lean arc42 and MADR

Status: accepted

## Context

Logger has detailed API, installation, operational, and development documents,
but architectural knowledge and rationale are distributed across code, tests,
commit history, and maintainer knowledge.

## Options considered

- Keep architecture implicit in the existing documents and source.
- Introduce a complete requirements framework and architecture template.
- Maintain a lean arc42 description plus individual Markdown ADRs.

## Decision

Maintain a tailored arc42 description in `docs/architecture.md`, with
MADR-style decisions under `docs/adr/`. Keep one record per topic. Link to the detailed guides. Use req42 techniques selectively in `docs/requirements.md`.

## Rationale

The combination separates current truth from historical rationale, remains
readable without additional tooling, and scales to Logger without creating an
empty document tree.

## Consequences

- Current structure and enduring rationale have distinct, discoverable homes.
- Architecture changes can be reviewed with code in Git.
- Maintainers must update the architecture and ADR log as part of relevant changes.
- The documentation deliberately does not claim formal ISO/IEC/IEEE 42010 conformance.

## Verification

- Architecture: [Logger Architecture](../architecture.md)
- Requirements: [Logger Requirements](../requirements.md)

Check the [index](README.md) against the records and run
`tests/check-release-docs.sh` on the unpacked release to check local links.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0001-record-architecture-with-lean-arc42-and-madr)

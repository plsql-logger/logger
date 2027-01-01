[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md)

# Architectural decision log

See the [decision history since 3.1.1](history.md) for individual changes,
trade-offs, superseded approaches and upgrade implications. Update the
history when Logger's behavior changes or when you make or revise a
technical decision. Include bug fixes that change behavior even if they
need no separate ADR. Edits to wording, formatting or comments alone
need no history entry.

Each topic has one current decision. Each Markdown record describes the context,
options considered, decision, rationale, consequences and verification.
When a decision changes, update the record and explain the earlier choice
in the [decision history](history.md).

| ADR | Status | Decision |
| --- | --- | --- |
| [ADR-PLSQL-LOGGER-0001](ADR-PLSQL-LOGGER-0001-record-architecture-with-arc42-and-madr.md) | accepted | Record architecture with lean arc42 and MADR |
| [ADR-PLSQL-LOGGER-0002](ADR-PLSQL-LOGGER-0002-persist-logs-in-autonomous-transactions.md) | accepted | Persist logs in autonomous transactions |
| [ADR-PLSQL-LOGGER-0003](ADR-PLSQL-LOGGER-0003-use-conditional-compilation-for-deployment-variants.md) | accepted | Use conditional compilation for deployment variants |
| [ADR-PLSQL-LOGGER-0004](ADR-PLSQL-LOGGER-0004-deploy-one-schema-with-optional-consumers.md) | accepted | Deploy one owning schema with optional consumers |
| [ADR-PLSQL-LOGGER-0005](ADR-PLSQL-LOGGER-0005-use-rerunnable-state-aware-installation.md) | accepted | Use rerunnable, state-aware installation |
| [ADR-PLSQL-LOGGER-0007](ADR-PLSQL-LOGGER-0007-store-log-timestamps-in-utc.md) | accepted | Store log timestamps in UTC |
| [ADR-PLSQL-LOGGER-0008](ADR-PLSQL-LOGGER-0008-cache-preferences-with-graceful-fallback.md) | accepted | Cache preferences with graceful fallback |
| [ADR-PLSQL-LOGGER-0010](ADR-PLSQL-LOGGER-0010-enforce-retention-with-database-scheduler-jobs.md) | accepted | Enforce retention with database scheduler jobs |
| [ADR-PLSQL-LOGGER-0011](ADR-PLSQL-LOGGER-0011-keep-build-and-test-cores-provider-independent.md) | accepted | Keep build and test cores provider-independent |
| [ADR-PLSQL-LOGGER-0013](ADR-PLSQL-LOGGER-0013-route-preference-writes-through-the-api.md) | accepted | Route preference writes through the API |
| [ADR-PLSQL-LOGGER-0014](ADR-PLSQL-LOGGER-0014-keep-request-context-in-session-package-state.md) | accepted | Keep request context in session package state |
| [ADR-PLSQL-LOGGER-0015](ADR-PLSQL-LOGGER-0015-preserve-test-settings-and-report-failures.md) | accepted | Preserve compiler settings and report scenario failures |
| [ADR-PLSQL-LOGGER-0016](ADR-PLSQL-LOGGER-0016-install-package-before-dependents.md) | accepted | Install LOGGER before its dependents |
| [ADR-PLSQL-LOGGER-0017](ADR-PLSQL-LOGGER-0017-validate-levels-before-purge.md) | accepted | Validate levels before logging and purge |
| [ADR-PLSQL-LOGGER-0018](ADR-PLSQL-LOGGER-0018-use-utc-for-timers.md) | accepted | Measure named timers in UTC |
| [ADR-PLSQL-LOGGER-0019](ADR-PLSQL-LOGGER-0019-restart-named-timers.md) | accepted | Restart an active timer in place |
| [ADR-PLSQL-LOGGER-0020](ADR-PLSQL-LOGGER-0020-isolate-logging-failures.md) | accepted | Isolate logging failures |
| [ADR-PLSQL-LOGGER-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md) | accepted | Bound client overrides and separate consumer privileges |
| [ADR-PLSQL-LOGGER-0022](ADR-PLSQL-LOGGER-0022-filter-sensitive-snapshots.md) | accepted | Filter sensitive snapshots before persistence |
| [ADR-PLSQL-LOGGER-0023](ADR-PLSQL-LOGGER-0023-check-object-identity-before-ddl.md) | accepted | Check object identity before DDL |
| [ADR-PLSQL-LOGGER-0024](ADR-PLSQL-LOGGER-0024-preserve-scn-without-capture.md) | accepted | Preserve historical SCNs without collecting new ones |
| [ADR-PLSQL-LOGGER-0025](ADR-PLSQL-LOGGER-0025-buffer-recent-calls-in-session-memory.md) | accepted | Buffer recent calls in session memory |
| [ADR-PLSQL-LOGGER-0026](ADR-PLSQL-LOGGER-0026-set-levels-per-scope.md) | accepted | Set levels per scope |

New architecturally significant choices must add or update an ADR when they
are made. Implementation detail, routine bug fixes, and easily reversible local
choices do not require an ADR.

---

[← Documentation](../README.md) · [Back to top](#architectural-decision-log)

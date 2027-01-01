[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Logger architecture

This is the architecture specification for Logger. It follows the twelve
sections of [arc42](https://arc42.org/) in a deliberately lean form. Detailed
user, API, installation, and development instructions remain in their existing
documents and are linked instead of repeated here.

The [decision log](adr/README.md) records why architecturally significant
choices were made. Decisions reconstructed from the existing implementation
are marked as accepted.

## 1. Introduction and goals

Logger is an installable PL/SQL logging and debugging framework for Oracle
Database. Its purpose, scope, non-goals, stakeholders, functional requirements,
and measurable quality goals are authoritative in
[Logger Requirements](requirements.md). This architecture describes how the
system realizes those drivers.

Functional details are specified in the [Logger API](logger-api.md), while
installation requirements and operational procedures are defined in the
[installation guide](installation.md).

## 2. Constraints

Runtime, language, privilege, compatibility, and timestamp constraints are
authoritative in
[Requirements: Constraints and assumptions](requirements.md#constraints-and-assumptions).
They have these architectural consequences:

- Logger is an in-schema SQL and PL/SQL component rather than an external service.
- The public `LOGGER` package forms the application-facing compatibility boundary.
- Target capabilities such as APEX availability are detected
  during configuration instead of being universal dependencies.
- Artifact validation requires a live compatible Oracle database.

## 3. Context and scope

```mermaid
flowchart LR
    App[PL/SQL or APEX application] -->|LOGGER package calls| Logger[Logger schema]
    Admin[DBA / operator] -->|install, configure, validate, purge| Logger
    Logger -->|autonomous writes| DB[(Oracle tables)]
    Logger -->|optional session state reads| APEX[Oracle APEX dictionary and session]
    Consumer[Consumer schema] -->|grants and synonyms| Logger
    Scheduler[DBMS_SCHEDULER] -->|purge and expiry jobs| Logger
```

Logger owns log data and preferences. Client applications provide messages and
session context through the package API; they do not participate in Logger's
internal transaction. A consumer schema can use grants and synonyms instead of
owning another Logger installation.

## 4. Solution strategy

- Persist log records in schema-owned tables through a stable PL/SQL package.
- Isolate logging writes with autonomous transactions.
- Resolve the effective log level before doing expensive diagnostic work.
- Use the PL/SQL function result cache for the numeric global level,
  preference values and client override rows.
- Compile optional APEX, plugin, debug, and no-op paths through
  `PLSQL_CCFLAGS` derived by `logger_configure`.
- Treat installation scripts as both fresh-install and forward-upgrade scripts.
- Supply scheduled maintenance for retention and expired client preferences.

## 5. Building-block view

| Building block | Responsibility |
| --- | --- |
| `LOGGER` package | Public API, filtering, context capture, persistence, configuration and purge operations |
| `LOGGER_BUFFER` package | Internal session memory for the optional log buffer |
| `LOGGER_LOGS` and `LOGGER_LOGS_APEX_ITEMS` | Persistent log records and optional APEX item values |
| `LOGGER_PREFS` | Typed global configuration, retention and plugin settings |
| `LOGGER_PREFS_BY_CLIENT_ID` | Expiring per-client log-level and call-stack overrides |
| `LOGGER_SCOPE_LEVELS` | Levels for a scope and everything below it, optionally expiring |
| Sequences and triggers | Log/APEX-item identity generation, preference write enforcement, normalization and validation |
| Views | Operational projections for recent and terse log inspection |
| `LOGGER_CONFIGURE` and `VALIDATE_LOGGER` | Feature detection, compilation, repair and validity verification |
| Installer and generators | Rerunnable schema evolution plus full, no-op and uninstall artifacts |
| Optional Scheduler jobs | Daily retention purge and hourly removal of expired client preferences |
| Grant and synonym scripts | Controlled use from consumer schemas |

The source layout mirrors these blocks under `source/`. Build and test
orchestration is described in the [development guide](development-guide.md).

## 6. Runtime view

### Log call

1. The application calls a public `LOGGER` routine.
2. Logger resolves the effective global or client-specific level.
3. A suppressed call returns before expensive context collection.
4. An accepted call collects the requested session and call-site information.
5. A private writer inserts and commits the record in an autonomous transaction.
   The public `ins_logger_logs` uses the same writer without the level check.
   A persistence failure is rolled back and contained so it cannot fail the caller.
6. An optional error plugin is invoked only in a build compiled with that plugin.

Consequently, rollback of the application transaction does not remove a log
record, and a persistence failure is contained by the package's internal error path.
The synchronous plugin runs autonomously after persistence. Failures are
visible through session diagnostics. Strict mode also propagates callback
exceptions. See [ADR-0020](adr/ADR-PLSQL-LOGGER-0020-isolate-logging-failures.md).

### Configuration and repair

`logger_configure` detects APEX, plugin configuration and debug mode.
It replaces the compilation flags on both the specification and body,
removing obsolete settings inherited from earlier installations. `validate_logger`
extends this by recompiling dependent objects and failing if invalid Logger
objects remain. This is also the required recovery path after Data Pump import.

### Maintenance

By default, the optional `LOGGER_PURGE_JOB` invokes preference-driven purge daily. The purge operation
uses autonomous transactions and commits per affected level. The hourly
`LOGGER_UNSET_PREFS_BY_CLIENT` job removes expired client overrides.
See [ADR-PLSQL-LOGGER-0010](adr/ADR-PLSQL-LOGGER-0010-enforce-retention-with-database-scheduler-jobs.md).

## 7. Deployment view

The normal deployment unit is one Logger-owning Oracle schema. Applications may
run in that schema or in consumer schemas connected through object grants and
synonyms. The owner can be locked after grants have been established.
See [ADR-PLSQL-LOGGER-0004](adr/ADR-PLSQL-LOGGER-0004-deploy-one-schema-with-optional-consumers.md).

The full and no-op artifacts expose the same package specification. The no-op
body deliberately avoids persistence, enabling applications to retain their
instrumentation without a runtime logging implementation. See
[ADR-PLSQL-LOGGER-0003](adr/ADR-PLSQL-LOGGER-0003-use-conditional-compilation-for-deployment-variants.md).

The release build and core test runners consume Oracle connection strings and
do not own a container runtime. Optional fresh-database wrappers delegate
provisioning directly to Oracle's official container images through a small
repository-local Podman lifecycle helper. See
[ADR-PLSQL-LOGGER-0011](adr/ADR-PLSQL-LOGGER-0011-keep-build-and-test-cores-provider-independent.md).

## 8. Cross-cutting concepts

### Transactions

Log persistence and maintenance operations use explicitly owned transaction
boundaries independently of the application. Ordinary preference DML retains
its documented API transaction semantics. See
[ADR-PLSQL-LOGGER-0002](adr/ADR-PLSQL-LOGGER-0002-persist-logs-in-autonomous-transactions.md).

### Time

Logger writes `LOGGER_LOGS.TIME_STAMP` in UTC. Upgrades preserve existing
timestamps. Operators can [convert historical rows separately](upgrade.md#utc-timestamps-and-optional-conversion)
with a verified source zone and ID boundary. See
[ADR-PLSQL-LOGGER-0007](adr/ADR-PLSQL-LOGGER-0007-store-log-timestamps-in-utc.md).

Named timers also sample UTC at start and stop. They remain session-local.
See [ADR-PLSQL-LOGGER-0018](adr/ADR-PLSQL-LOGGER-0018-use-utc-for-timers.md).

### Configuration precedence and caching

Global preferences are stored in `LOGGER_PREFS`. An unexpired
`LOGGER_PREFS_BY_CLIENT_ID` row can override level and call-stack behavior for a
client identifier. Check the cached expiry on each access. Sessions without
a client identifier read the cached numeric level directly. Call-stack
and plugin selection use the same transaction visibility as `get_pref`.
Administrative checks and the protection line in `status` read the committed
value in an autonomous transaction. See [preference visibility](operations.md#preference-visibility).
See [ADR-PLSQL-LOGGER-0008](adr/ADR-PLSQL-LOGGER-0008-cache-preferences-with-graceful-fallback.md).

Without an active client override, the longest matching row in
`LOGGER_SCOPE_LEVELS` decides before the global level. Each session keeps the
rules in memory. `AIUD_LOGGER_SCOPE_LEVELS` gives every change a new revision
next to the global level, and a session reloads the rules when it differs.
See [ADR-PLSQL-LOGGER-0026](adr/ADR-PLSQL-LOGGER-0026-set-levels-per-scope.md).

Use the package API for preference changes. During regular operation the
trigger rejects direct INSERT and UPDATE and validates package writes. DELETE is outside its scope.
Two internal columns on the LEVEL row save a second lookup per call. `HISTORY_SIZE` is a
copy of `ERROR_HISTORY`, which `validate_logger` repairs if needed. `SCOPE_REVISION` belongs to
`AIUD_LOGGER_SCOPE_LEVELS`, so the preference trigger does not guard it. Do not change either. See
[ADR-PLSQL-LOGGER-0013](adr/ADR-PLSQL-LOGGER-0013-route-preference-writes-through-the-api.md).

### Why Logger retired the Global Application Context

A rolled-back configuration change could send the next session's error to
the wrong plugin. The same problem could leave call stacks disabled after
a rollback, or enabled after a commit. The preference table held the right
value in each case. Logger had copied a different value into a shared
Oracle Application Context. Clearing it in a trigger happened too early.
Another transaction could repopulate it before the writer committed.

Logger now caches the **numeric global level** in the PL/SQL function result
cache. It reads stack and plugin settings through the preference API.
Oracle tracks changes to the underlying tables. This removes manual
invalidation and the five-second refresh timer. Client overrides still
expire on time because Logger checks the clock on every lookup.

**What did we trade?** In a local Oracle Free 23.26.3 test, a suppressed
`logger.log` took 5.97 µs with the context, 7.06 µs with the old fallback
and 3.59 µs with the numeric-cache prototype. A separate control run on
the integrated package took 3.73 µs. With the result cache bypassed,
the prototype took 15.55 µs. Open preference writes also made level checks
slower. We chose consistent transaction visibility and a single lookup path
over maintaining a second cache for those cases. See the
[decision history](adr/history.md#why-the-global-application-context-was-retired)
for the measurement scope and limits.

### Session-local request context

Reference IDs, scope allow/deny filters, the log buffer and timer nesting are
Oracle package state scoped to the physical database session. Callers using a
connection pool must call `logger.reset_session` before returning a connection.
See [ADR-PLSQL-LOGGER-0014](adr/ADR-PLSQL-LOGGER-0014-keep-request-context-in-session-package-state.md)
and, for the buffer, [ADR-PLSQL-LOGGER-0025](adr/ADR-PLSQL-LOGGER-0025-buffer-recent-calls-in-session-memory.md).

### Security

New installations protect global settings and purge by default. Every package
consumer can set temporary client overrides. Grant package access, log reads
and APEX snapshot reads separately.
See [ADR-0021](adr/ADR-PLSQL-LOGGER-0021-bound-client-overrides.md).

APEX capture uses metadata and session exclusions. The application remains
responsible for secrets in ordinary text fields and custom headers.
See [ADR-0022](adr/ADR-PLSQL-LOGGER-0022-filter-sensitive-snapshots.md).

### Compatibility and schema evolution

The package specification is the public compatibility boundary. Schema scripts
inspect dictionary state before applying changes, allowing one artifact to
serve fresh installations and supported upgrade paths. See
[ADR-PLSQL-LOGGER-0005](adr/ADR-PLSQL-LOGGER-0005-use-rerunnable-state-aware-installation.md).

## 9. Architecture decisions

The authoritative records are in the [architectural decision log](adr/README.md).
This section intentionally contains only the index, avoiding two copies of each
decision.

## 10. Quality requirements

The measurable and independently versioned quality scenarios are authoritative
in [Requirements](requirements.md#quality-requirements). Architecture choices
refer to those identifiers rather than repeating their acceptance criteria.

## 11. Risks and technical debt

- The APEX session tests need a prepared application and run separately from
  the standard suite. Other APEX versions and localized metadata are unverified.
- Every package consumer can set another client identifier's temporary level,
  including OFF. The expiry limits the duration.
- Conditional compilation makes the installed body environment-specific;
  copying compiled objects without reconfiguration can preserve stale flags.
- Without active Scheduler jobs, operators must schedule `logger.purge` and `logger.unset_client_level` externally.
- The no-op build shares the API but intentionally does not reproduce logging
  side effects; consumers must not treat persistence as part of that variant's contract.

Project work items are tracked outside this public architecture document; only
confirmed architectural risks and debt belong here.

## 12. Glossary

| Term | Meaning |
| --- | --- |
| Client identifier | Oracle session value used to select a temporary Logger preference override |
| Consumer schema | Schema that calls a Logger installation owned by another schema |
| Full build | Normal Logger implementation with persistence |
| No-op build | API-compatible implementation with logging side effects disabled |
| Effective level | Resolved threshold after global and applicable client-specific preferences |
| Logger context | Legacy namespace retained on upgrade and unused at runtime |

---

[← Documentation](README.md) · [Back to top](#logger-architecture) · [Architectural decision log →](adr/README.md)

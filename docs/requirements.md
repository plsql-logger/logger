[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Logger requirements

This document defines Logger's durable product intent and the requirements that
drive its architecture. The [Logger API](logger-api.md) is authoritative for
individual procedure contracts; this document describes system-level outcomes.

Project profile: library with a data/database-component overlay. Service-level
objectives and network threat modeling are not applicable to this in-database
component; data ownership, retention, migration, privileges, and compatibility are.

## Purpose and scope

Logger provides persistent, controllable diagnostic instrumentation for PL/SQL
applications on Oracle Database. It supports application debugging, error
recording, timing, operational inspection, and optional Oracle APEX context.

In scope are the PL/SQL API, schema objects, configuration, log retention,
installation and supported upgrades, consumer-schema access, full and no-op
artifacts, and recovery after schema transport.

## Non-goals

- Logger is not a centralized log aggregation or alerting service.
- Logger does not manage Oracle Database backup and recovery.
- Logger does not guarantee confidentiality after a deployment grants a
  consumer access to sensitive log data.
- Logger does not provide automatic downgrade migrations.
- Logger does not require Oracle APEX or a Global Application Context.

## Stakeholders

| Stakeholder | Need |
| --- | --- |
| Application developer | Stable instrumentation API and actionable diagnostic context |
| Database administrator | Controlled privileges, bounded storage, repeatable deployment and repair |
| Application operator | Persistent and queryable evidence when application work fails |
| Logger maintainer | Reproducible artifacts, supported upgrade paths and regression evidence |

## Functional requirements

### REQ-PLSQL-LOGGER-0001: Persist accepted log calls

Status: accepted

Logger must persist a log call whose level and scope pass the effective filter,
including its level, UTC timestamp, text, scope, and available session context.

Acceptance evidence: the normal owner-schema and consumer integration suites in
`tests/logger_test.sql` and `tests/logger_consumer_test.sql`.

### REQ-PLSQL-LOGGER-0002: Suppress rejected log calls

Status: accepted

Logger must not persist a log call whose level or scope fails the effective
filter.

Acceptance evidence: level and scope-filter cases in `tests/logger_test.sql` and
`tests/logger_regression_test.sql`.

### REQ-PLSQL-LOGGER-0003: Provide bounded configuration overrides

Status: accepted

Logger must support global preferences and expiring client-specific level and
call-stack overrides. Check expiry on access even without the optional hourly
cleanup job. Verify client switches and cache hits in `tests/sql/logger/test_session.sql`.

Acceptance evidence: preference, client-level, expiry, and permission cases in
`tests/logger_test.sql`, `tests/logger_regression_test.sql`, and
`tests/logger_permissions_test.sql`.

### REQ-PLSQL-LOGGER-0004: Maintain log data

Status: accepted

Logger must support preference-driven retention by log level and removal
of expired client preferences. Install missing maintenance jobs when allowed,
preserve existing jobs and report when external scheduling is needed.
A newly created purge job must wait at least 24 hours before its first run.

Invalid thresholds and retention settings must stop purge before the
first delete. PERMANENT entries must survive every purge threshold.

Acceptance evidence: purge and retention cases in `tests/logger_test.sql`,
`tests/sql/logger/test_level_purge.sql` and
the installation and upgrade checks in `tests/test-optional-jobs.sh`.

### REQ-PLSQL-LOGGER-0005: Support optional deployment capabilities

Status: accepted

Logger must install without Oracle APEX, `CREATE JOB` or `CREATE ANY CONTEXT`. APEX
integration and Scheduler jobs remain optional. The runtime must resolve
preferences independently of any application context. The no-op artifact must retain the public package contract while
performing no logging writes.

Acceptance evidence: restricted owner, APEX, normal, debug, and no-op paths in
`tests/run-tests-against-db.sh` and `tests/logger_noop_test.sql`.

### REQ-PLSQL-LOGGER-0006: Contain diagnostic failures

Status: accepted

Logger must not fail an instrumented application operation solely because an
internal log insert fails. Plugin callbacks are an explicit extension boundary
and follow their separately documented exception contract.

Acceptance evidence: the failure behavior documented for `INS_LOGGER_LOGS` in
[Logger API](logger-api.md), the constraint failure in `tests/logger_runtime_test.sql`
and the forced insert failures in `tests/sql/logger/test_failure_isolation.sql`.
No test exhausts actual storage such as a full tablespace.

### REQ-PLSQL-LOGGER-0007: Preserve session-local diagnostic context

Status: accepted

Logger must allow a database session to attach a default reference ID and
scope filters to subsequent calls without changing every call site. It must
provide explicit APIs to clear that state for connection-pool reuse.

Acceptance evidence: reference-ID and scope-filter behavior in
`tests/logger_test.sql` and `tests/logger_regression_test.sql`; rationale is recorded in
[ADR-PLSQL-LOGGER-0014](adr/ADR-PLSQL-LOGGER-0014-keep-request-context-in-session-package-state.md).

## Quality requirements

### QAS-PLSQL-LOGGER-0001: Caller transaction isolation

Status: accepted

| Element | Definition |
| --- | --- |
| Source | Instrumented application code |
| Stimulus | Write an accepted log entry and then roll back the application transaction |
| Environment | Supported Oracle Database with a full Logger installation |
| Artifact | Logger persistence path |
| Response | The log row remains committed while the application's uncommitted changes are rolled back |
| Measure | Exactly one matching log row remains and no application row from the rolled-back transaction remains |

Verification: `tests/logger_runtime_test.sql` inserts an application row,
writes one log and forces a second insert to fail. The caller retains its
savepoint and rolls back its row. Exactly one successful log remains.
Verification status: `automated`.
Architectural rationale is recorded in
[ADR-PLSQL-LOGGER-0002](adr/ADR-PLSQL-LOGGER-0002-persist-logs-in-autonomous-transactions.md).

### QAS-PLSQL-LOGGER-0002: Supported upgrade recovery

Status: accepted

| Element | Definition |
| --- | --- |
| Source | Database administrator |
| Stimulus | Run the current installer over a supported legacy schema and repeat the installation |
| Environment | Each upgrade scenario maintained by the integration harness |
| Artifact | Installer, schema migrations, and `validate_logger` |
| Response | Installation preserves historical timestamps and leaves all Logger objects valid |
| Measure | Every supported upgrade leaves zero invalid Logger objects, unchanged historical timestamps and new writes in UTC |

Verification: upgrade and reinstall scenarios in
`tests/run-tests-against-db.sh`. Verification status: `automated`. Rationale is recorded in
[ADR-PLSQL-LOGGER-0005](adr/ADR-PLSQL-LOGGER-0005-use-rerunnable-state-aware-installation.md).
The UTC representation decision is recorded in
[ADR-PLSQL-LOGGER-0007](adr/ADR-PLSQL-LOGGER-0007-store-log-timestamps-in-utc.md).

### QAS-PLSQL-LOGGER-0003: Deployment-variant compatibility

Status: accepted

| Element | Definition |
| --- | --- |
| Source | Maintainer building a release artifact |
| Stimulus | Build and install each supported full, debug, APEX/non-APEX, and no-op variant |
| Environment | Database scenarios represented by the build and integration harnesses |
| Artifact | Generated Logger artifacts and public package specification |
| Response | Each variant compiles and its applicable contract suite succeeds |
| Measure | No compilation error, invalid Logger object, failed applicable contract test, or public package-specification divergence |

Verification: `tests/run-build-tests.sh`, `tests/run-tests-against-db.sh`, and
the variant-specific SQL suites. Verification status: `automated`.
Rationale is recorded in
[ADR-PLSQL-LOGGER-0003](adr/ADR-PLSQL-LOGGER-0003-use-conditional-compilation-for-deployment-variants.md).

### QAS-PLSQL-LOGGER-0004: Suppressed calls avoid persistence

Status: accepted

| Element | Definition |
| --- | --- |
| Source | Instrumented application below the effective log level |
| Stimulus | Execute the suppressed logging and timer workloads |
| Environment | Controlled performance matrix documented by the test harness |
| Artifact | Effective-level lookup and suppressed-call path |
| Response | Logger returns without constructing or inserting a log record |
| Measure | The workload produces zero log rows; its elapsed time is reported separately for comparison without claiming a fixed performance threshold |

Verification: `tests/run-performance-tests.sh` and
`tests/logger_performance_workload.sql`. Verification status: `automated`.
The cache strategy is recorded in
[ADR-PLSQL-LOGGER-0008](adr/ADR-PLSQL-LOGGER-0008-cache-preferences-with-graceful-fallback.md).

### QAS-PLSQL-LOGGER-0005: Administrative access boundary

Status: accepted

| Element | Definition |
| --- | --- |
| Source | Consumer schema with package execution permission |
| Stimulus | Invoke protected global preference, level, or purge operations while `PROTECT_ADMIN_PROCS` is `TRUE` |
| Environment | Owner/consumer deployment |
| Artifact | Logger administrative API |
| Response | The operation is rejected and global configuration or log data is unchanged |
| Measure | Every protected operation raises the documented application error; temporary client levels are not protected |

Verification: `tests/logger_permissions_test.sql`; the deployment boundary is
recorded in
[ADR-0021](adr/ADR-PLSQL-LOGGER-0021-bound-client-overrides.md).
Verification status: `automated`.

## Database compatibility

**Database choice.** Logger supports new installations and upgrades on both
Oracle Database 19c and Oracle AI Database 26ai (23.x). Start new projects
on 26ai and plan migration for applications still running on 19c.

Oracle AI Database 26ai follows Oracle Database 23ai in the same 23.x
release family. When checking compatibility, use the full version number
reported by the database.

**Future of 19c.** Core development follows the latest 26ai release. We expect
to support 19c for as long as Oracle publishes Release Updates for it. The RU
age limit below applies throughout that period.

**Recommended patch level.** Apply the latest available patches to development,
test and production databases.

**Support window.** For both Oracle Database 19c and Oracle AI Database
26ai, support covers RUs published no more than twelve months before the
report. Use the RU publication date, regardless of when it was installed.
On older RUs, patch first and reproduce the issue. Logger does not block
installation based on RU age or maintain workarounds for features missing
outside this window.

**Technical targets.** The core aims to run from 19.3 and 23.26.0 on the
respective lines. These targets do not certify every intermediate RU.
Optional integrations such as APEX and native SQL BOOLEAN depend on the
features available in the target database.

**Test evidence for 27.1.1.** One ZIP built from the release source passed the
[compatibility matrix](adr/history.md#upgrade-and-application-compatibility-evidence)
in all six environments. Each run covered a direct upgrade from 3.1.1 and a
restricted fresh installation.

| Full version | Edition | Compatible setting | RU patch | Client |
|---|---|---|---|---|
| `19.33.0.0.0` | Enterprise Edition | `19.0.0` | 39915792 | SQL*Plus 19.33 |
| `19.33.0.0.0` | Standard Edition 2 | `19.0.0` | 39915792 | SQL*Plus 19.33 |
| `23.26.4.0.0` | Enterprise Edition | `23.6.0` | 40007731 | SQL*Plus 23.26.4 |
| `23.26.4.0.0` | Standard Edition 2 | `23.6.0` | 40007731 | SQL*Plus 23.26.4 |
| `23.26.3.0.0` | Free | `23.6.0` | as delivered | SQLcl 26.3.2 |
| `23.26.3.3.0` | Autonomous Database Free, APEX 26.1.5 | `23.5.0` | as delivered | SQLcl 26.3.2 |

Both Enterprise Edition and both Standard Edition 2 databases also passed the
direct upgrade from the published 27.1.0 ZIP, the 3.1.1 compatibility checks,
the installer safeguards and a Data Pump export and import into a differently
named schema. Checks for partitioned log tables and fine-grained auditing ran
on Enterprise Edition only. Standard Edition 2 lacks these features.

The item filter and failure isolation passed in a live APEX session on ADB Free
with 27.1.0. Version 27.1.1 does not change this code.
Report the exact RU and COMPATIBLE alongside failures.

**19c source review.** The core uses dictionary checks and ordinary DDL.
It does not depend on schema annotations. It also avoids the conditional
DDL syntax and DBMS_DEVELOPER described in [Oracle RU 19.28](https://docs.oracle.com/en/database/oracle/oracle-database/19/newft/ru-19-28.html).
The Logger indexes use columns directly, without user-defined functions
on protected arguments. The [RU 19.33 changes](https://docs.oracle.com/en/database/oracle/oracle-database/19/newft/ru-19-33.html)
reviewed here therefore provide no reason to raise the core target.
The 19.33 run verifies that RU. The 19.3 technical target remains untested.

## Constraints and assumptions

- Apply the [database compatibility policy](#database-compatibility) to the Logger core.
- SQL and PL/SQL are the implementation and deployment languages.
- Oracle DDL commits implicitly; installation cannot be one rollbackable transaction.
- The `LOGGER` package specification is the public application compatibility boundary.
- Operators own grants, storage capacity, backup, recovery, and Data Pump procedures.
- New `LOGGER_LOGS` entries use UTC. Historical conversion is optional.

## Data and compatibility policy

Persistent log data must have explicit ownership, and consumer access must be
granted deliberately. Retention is configuration-driven; permanent records are
exempt from normal purge behavior. Forward schema evolution is supported for
the upgrade paths maintained by the integration suite. Public API or stored-data
changes require compatibility, migration, and verification evidence.

---

[← Documentation](README.md) · [Back to top](#logger-requirements) · [Logger architecture →](architecture.md)

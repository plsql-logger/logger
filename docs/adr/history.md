[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# Decision history since OraOpenSource Logger 3.1.1

The chapters trace the decisions behind PL/SQL Logger since OraOpenSource
Logger 3.1.1, including changes after the first fork release. For a deployment, start with the
[upgrade guide](../upgrade.md). For the design in force today, see the
[decision records](README.md).

The account draws on the source, [changelog](../../CHANGELOG.md), decisions
and original installer. Where a change left no written rationale, the
entry describes its observable effect. Measurements belong to the stated
test conditions. No intermediate build is required for a direct upgrade.

1. [Compatibility with OraOpenSource Logger](#compatibility-with-oraopensource-logger)
2. [Messages and application state](#messages-and-application-state)
3. [Errors and callbacks](#errors-and-callbacks)
4. [Access and configuration](#access-and-configuration)
5. [Preference caching](#preference-caching)
6. [Installation and recovery](#installation-and-recovery)
7. [Time and retention](#time-and-retention)
8. [APEX and sensitive data](#apex-and-sensitive-data)
9. [Performance and storage](#performance-and-storage)
10. [Building and testing Logger](#building-and-testing-logger)
11. [Release evidence](#release-evidence)
12. [Documentation and maintenance](#documentation-and-maintenance)

## Compatibility with OraOpenSource Logger

The starting point is an application that already uses Logger. Its
calls must still compile, its error handler must still report the original
failure and its operators must know which stored values change meaning.

[ADR-0004](ADR-PLSQL-LOGGER-0004-deploy-one-schema-with-optional-consumers.md) · [ADR-0005](ADR-PLSQL-LOGGER-0005-use-rerunnable-state-aware-installation.md)

### A reproducible starting point

- **Baseline.** The fork started with a source import. Use the
  checksum-pinned 3.1.1 installer in
  `tests/fixtures/oraopensource-3.1.1` for compatibility checks. A source
  import alone cannot reproduce what an existing consumer installed.
- **From downloaded fixtures to a local reference.** Downloading historical
  installers tied local upgrade tests to the repository host. Pinning
  the original 3.1.1 distribution lets every runner start with the same schema.
  Intermediate builds of the fork are never upgrade prerequisites.
- **Upgrade contract.** Verify the local OraOpenSource 3.1.1 fixture by
  checksum before installation. Compare public overloads against the
  original dictionary metadata, recompile the legacy caller with five
  expected deprecation warnings and run its positional `time_start` and
  `ins_logger_logs` calls. Check existing timestamps and SCNs, execute-only
  consumers, installer reruns and the restricted fresh installation.

Three models independently compared the package, installer and guides
with 3.1.1. Findings from that comparison were reproduced on 19.33 and
23.26.4 before changes were made. Two further reviews looked for upgrade
obstacles from the perspectives of a DBA with a customized schema and a
developer maintaining existing applications.

### Reviewing the upstream issues

We reviewed each issue open in the OraOpenSource Logger repository
at the time of the fork and reached a decision on every question.
We reconsidered the 3.1.1 design against compatibility, reliability,
performance and maintainability. The outcome depended on the problem.

- **Fix a failure.** A failed log insert could cause the application to
  fail too. We isolated [persistence failures](ADR-PLSQL-LOGGER-0020-isolate-logging-failures.md).
- **Extend the API.** To trace one procedure or exclude a noisy one,
  callers can now set [scope filters](#correlation-and-scope-filters)
  for the current session.
- **Keep and explain existing behavior.** Applications need to adjust
  logging even when the owner account is locked. We kept
  [temporary client overrides](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md)
  available to package consumers and documented which other sessions they affect.

### Supported databases and feature choices

- **Database floor.** Choosing Oracle 19c removed older version branches
  and obsolete RAC workarounds. The fork also dropped the large-text-column
  variant. A single schema avoids divergent truncation rules and keeps the
  long-message path available through a CLOB.
- **Compatibility.** Keep the core targets separate from the rolling RU
  support window and the systems actually exercised. Recommend current
  patches everywhere. Record VERSION_FULL and COMPATIBLE with bug reports.
  The review of conditional DDL, annotations and index definitions found
  no need to change the baseline or add a runtime branch.

- **Maintenance window for database releases.** Target the 23.x line for
  new projects and recommend migrating existing applications. Keep 19c
  compatibility only while Oracle publishes Release Updates for 19c.
  The [twelve-month RU window](../requirements.md#database-compatibility)
  applies independently of the technical targets and installer checks.

- **Native SQL BOOLEAN.** The existing PL/SQL overloads of
  tochar and append_param already accept values selected from SQL BOOLEAN
  expressions on 23ai and later. Adding another overload would duplicate
  the signature. Test SQL TRUE, FALSE and a typed NULL with both APIs.
  Keep native SQL syntax inside conditional compilation for versions above
  21. Use a typed PL/SQL variable for the portable NULL test. NULL keeps
  its parameter slot and remains distinct from the string FALSE.

### Positional calls and public state

- **Extending the API.** Typed parameters, return-ID overloads and a
  richer record let applications associate their own rows with a log entry.
  A query for the highest ID could return another session's insert. The
  fork also exposed a writable ID, which let callers corrupt this association.
- **Call compatibility.** Inserting optional parameters before
  existing ones changed positional calls. Preserve the 3.1.1 order for
  `time_start` and the eighth OUT argument of `ins_logger_logs`. Without
  an explicit level, gate timers at DEBUG and store TIMING. Use metadata
  comparison plus an actual pre-upgrade caller because metadata alone
  cannot establish default behavior.
- **Compatibility boundary.** Preserve ordinary 3.1.1 calls, including
  positional overloads, aliases, direct inserts, diagnostics, timers and
  formatting helpers. Deprecation gives callers a migration path without
  setting a removal date. SYS_CONTEXT and APEX remain valid entry types.
  Only their use as filter levels is deprecated. Debug-only declarations
  such as the former is_number and today's is_integer serve internal tests.
- **Session state.** The fork exposed g_log_id even though 3.1.1 kept it
  private. A caller could overwrite a committed ID or invent one after
  a skip. Expose last_log_id alongside the other read-only diagnostics.
  Keep nested plugin IDs local to the callback and restore the outer ID.
  A writable compatibility copy would create two sources of truth.
  Keep the scope lists and their type private as well. Direct writes
  bypassed case normalization and a FALSE entry still matched by key.
  Existing procedures cover changes and ok_to_log answers the effective
  logging question. No current consumer needs to enumerate the lists.
- **Parameters.** A variable named gc_empty_tab_param can contain data
  from an earlier request. Give every omitted p_params a fresh empty
  logger.tab_param(), including in debug builds. Keep the 3.1.1 variable
  deprecated for explicit arguments and clear it on reset_session.
- **Internal calls.** Bind the typed record directly to the dynamic plugin
  callback. Retain the deprecated get_plugin_rec for legacy observers.
  Restrict can_update_logger_prefs to BIU_LOGGER_PREFS with ACCESSIBLE BY.
  Keep the immutable g_pref_type_logger because the public get_pref default
  and schema code share it. No mutable state is exposed by this constant.
- **Client formatting.** A database procedure can print SQL*Plus settings
  but cannot apply them. Ship scripts/sqlplus_format.sql for direct use
  in SQL*Plus and SQLcl. Preserve the deprecated printing procedure.
- **Verification.** On Oracle Free 23.26.3, compare all 52 regular 3.1.1
  subprogram signatures and execute the stored caller across the upgrade.
  Check five PLW-06020 references and verify ordinary logging compiles
  without deprecation warnings. Exercise legacy parameter writes, reset,
  restricted access, recursion, failed inserts, debug and no-op builds.
  The [Enterprise Edition tests](#independent-checks-on-both-database-lines)
  repeated the collection and warning checks on 19c.

### Behavior that signatures miss

- **Restored behavior.** `sprintf` ignored `%d`. An early CLOB overload of
  `append_param` kept 500 characters where 3.1.1 kept 4,000. Plugin names with a
  schema and the SCN column of the recent-log views were gone. All four are back.
- **Schema compatibility.** The same comparison exposed rejected local
  indexes and a blocked uninstall retry after ORA-00054. See
  [partitioning and removal](#partitioning-and-removal).
- **Testing retained settings.** With fixture defaults alone, tests missed whether an upgrade keeps PROTECT_ADMIN_PROCS = FALSE and existing
  SELECT grants. The matrix now covers both and the delegated administration.
- **View compatibility.** Custom columns stay out of the recent-log views and a widened
  TEXT column is not used. Name both in the upgrade guide.
- **Backtrace.** Two reviewers expected `log_error` to lose the application's
  backtrace for a new client identifier, because the lookup handles NO_DATA_FOUND
  first. Oracle restores it. 19.33 and 23.26.4 store the same procedure as 3.1.1.
- **SCN.** An earlier installer dropped SCN on fresh installs and marked
  it unused on upgrade. Restore the nullable column to preserve existing
  values and keep the same queries working on both paths. See [ADR-0024](ADR-PLSQL-LOGGER-0024-preserve-scn-without-capture.md).

## Messages and application state

An application needs to recognise the same request across many calls.
A pooled database session can serve several requests, so every piece of
state needs an owner and a clear lifetime.

[ADR-0014](ADR-PLSQL-LOGGER-0014-keep-request-context-in-session-package-state.md) · [ADR-0018](ADR-PLSQL-LOGGER-0018-use-utc-for-timers.md) · [ADR-0019](ADR-PLSQL-LOGGER-0019-restart-named-timers.md)

### Correlation and scope filters

- **Reference IDs.** Add a session default and a per-call override so
  instrumentation can correlate messages without changing every call site.
  Type anchors keep the API aligned with the stored fields. Exercise it
  through a consumer schema as well as the owner.
- **Selective logging.** Session-local allow and deny lists let a caller
  narrow a trace without changing the global level. A string-indexed array
  could raise ORA-06502 after a change of `NLS_SORT` and lose entries.
  Lists preserve the filters when the sort order changes.
- **Log buffer.** See [ADR-0025](ADR-PLSQL-LOGGER-0025-buffer-recent-calls-in-session-memory.md).
  Patrick Barel proposed buffering suppressed calls in OraOpenSource pull
  requests 235 and 245. On Oracle Free 23.26.3 a suppressed call takes 3.7 µs
  without a buffer and 12 µs with one. PARAMS raises that to 14.7 µs.
- **Automatic error history.** Patrick Barel uses his extension in production with
  100 entries and hundreds of sessions, always on and written as rows. We added this as the
  central setting `ERROR_HISTORY`. Reading it as a second preference row made suppressed
  calls on Standard Edition 2 19.33 about 50% slower, 20.4 instead of 13.5 µs, even when
  switched off. A copy on the LEVEL row reduced that to about 2%.
- **No byte limit for log histories.** The first design also limited the content to 64 KiB
  per session. We removed it before the release, because a size of 100 did not always keep
  100 entries. PL/SQL needed about 500 to 800 bytes per entry on top of its content, so the
  limit never described the real memory anyway. 200,000 calls of changing length left the
  memory constant. Capture became 2 to 7% faster. We kept the maximum of 1000 entries and
  the default of 64 for `begin_buffer`.
- **Levels per scope.** See [ADR-0026](ADR-PLSQL-LOGGER-0026-set-levels-per-scope.md).
  The idea comes from Patrick Barel and Milco Numan, OraOpenSource pull
  request 229. There the scope outranked the client level.
- **Finding changed rules.** The first design read all rules as one cached
  text. Without a result cache even callers without rules paid about 60% more
  on Standard Edition 2 19.33, and with eight rules a call took 95 to 100 µs.
  Loading the rules once per session was fast, but running sessions missed
  changes until a reset, and a rollback could hide a valid rule. The revision
  on the LEVEL row keeps changes immediate and takes 13.4 µs without rules and
  17 to 20 µs with eight. A separate revision table would need a second read.
- **Expired rules in long sessions.** Expiry changes no revision. A match on an
  expired rule took 23 instead of 14 µs until the session ended, and 189 µs with
  32 nested rules. Reload once after such a match.
- **Validation.** `validate_logger` accepted a missing or disabled trigger on
  the scope rules. Name the trigger and fail.
- **Rules outside the API.** With CHAR semantics, direct DML could store
  scopes above 1000 bytes. The cached text of the first design overflowed and
  calls with a scope lost their entry. Declare the column in bytes and reject wider ones.
- **Pool reuse.** See [ADR-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md).
  Introduce reset_session to clear filters, timers, reference, diagnostics,
  callback data, strict mode and exclusions together after success or failure.
  Retain the pool's identifier and savepoints. An active callback cannot clear
  its own guard.
- **Scope inspection.** Clarify the development snapshot change in the
  changelog. OK_TO_LOG combines scope and level checks. There is no public
  enumeration of the private pattern lists.

### Formatting and parameter fidelity

- **Payload limits.** Expanding parameter and `sprintf` buffers to 32767
  bytes avoids truncating valid PL/SQL inputs in intermediate variables.
  A bounded CLOB preview keeps parameter logging from eagerly copying an
  entire LOB. The 3.1.1 comparison restored the 4,000-character preview
  for calls that previously went through the character overload.
- **Sparse parameter arrays.** COUNT + 1 can select an occupied
  index after a deletion. Append at LAST + 1, starting at 1 for an empty
  array. Reusing holes would change the order observed by FIRST and NEXT.
  Check the surviving values and the serialized EXTRA column.
- **Single-pass formatting.** 3.1.1 replaced `%s1` to `%s10` with
  regular expressions and passed the result to `utl_lms`. It expanded placeholders inside
  values again, read `%s10` as `%s1` followed by 0 and stopped at 4000 bytes. `utl_lms` knows
  no numbered placeholders, so going back would restore these errors. The Logger parser
  reads the format once.
- **Session settings.** `sprintf` now compares character codes, because linguistic
  comparison treated `%S` as a placeholder.
- **Multibyte text.** Reading the character after a placeholder into a
  PLS_INTEGER raised ORA-01426 for an emoji. The parser must preserve the
  next character just as 3.1.1 did.
- **Status output.** Escape labels and values at the HTML text
  boundary so a client identifier cannot introduce markup. Keep terminal
  output plain. Accept the documented HTML spelling as an alias for HTTP
  while retaining automatic selection. Test both output destinations with
  a client-specific override and reserved characters.

### Named timers and elapsed time

- **Timer controls.** Scope and an explicit level let developers trace a
  particular operation. An interval result avoids parsing display text.
  Timer keys follow the public unit-name capacity. Recording the start
  independently of the threshold lets an application stop a timer even
  after its logging level changes.
- **Named timers.** See [ADR-0018](ADR-PLSQL-LOGGER-0018-use-utc-for-timers.md). Session-local
  timestamps made a change of UTC offset look like elapsed time. Use UTC
  at both ends while retaining interval precision and the public API.
  Verify forward and backward offset changes across all stop variants.
- **Repeated timer names.** See [ADR-0019](ADR-PLSQL-LOGGER-0019-restart-named-timers.md). Keep the
  latest start as in 3.1.1. Derive indentation from active names to avoid
  accumulating an extra level on every restart.
- **Indentation.** Earlier formatting overflowed beyond 100 active timers.
  Record starts at every level and cap indentation so that
  thousands of unfinished timers cannot overflow the message.
- **Name lookup.** A string-indexed array could fail after a change of
  `NLS_SORT`. Scanning every timer slowed each call when thousands of
  timers remained active. Keep a list with an index rebuilt on ORA-06502.
  As in 3.1.1, the current language settings determine equality. If two
  names become equal, keep the latest start. A regression check stops
  the merged timer and verifies that the next timer has no indentation.
- **Elapsed time.** The previous conversion discarded the interval day
  field and could leave a decimal point after a whole second. Format the
  interval fields separately. Preserve two digits for seconds and up to
  six fractional digits, trimming zeros only after the decimal point.
  Prefix nonzero days and preserve the sign if the clock moves backwards.
  Both the returned string and the STOP row use this representation.
  Expose the formatter only in debug builds so exact boundaries can be
  tested without sleeping or changing the clock. Numeric and interval
  return values use the same underlying UTC measurements as before.
- **Relative dates.** A negative difference always took the seconds branch
  and received the suffix ago. Select units from the absolute duration in
  whole DATE seconds, then apply the direction. Keep the existing thresholds
  and rounding, including calendar months and tenths of a year. Choose the
  singular for a displayed value of one. Equal inputs yield `0 seconds ago`.
  Return NULL for an unknown date or reference instead of an incomplete
  label. Keep SYSDATE as the one-argument reference and UTC in the terse
  view. An unconverted historical wall-clock value can appear ahead of
  UTC. Describe that difference without inferring an old time zone.

## Errors and callbacks

A logging failure in an exception handler can hide the application error.
The main insert, callback and APEX snapshot therefore have separate
failure boundaries. The application can inspect the outcome of each call.

[ADR-0002](ADR-PLSQL-LOGGER-0002-persist-logs-in-autonomous-transactions.md) · [ADR-0020](ADR-PLSQL-LOGGER-0020-isolate-logging-failures.md)

### Transaction boundaries and diagnostics

- **From containment to observable failure.** The low-level insert began
  catching persistence failures so instrumentation could not abort a
  business operation. That kept the caller running but left it unable
  to distinguish a failed write from a filtered message. Removing duplicate
  error stacks and stale IDs in function returns addressed only part of
  the problem. Procedures need the same guarantees.
- **Caller transaction isolation.** See [ADR-0002](ADR-PLSQL-LOGGER-0002-persist-logs-in-autonomous-transactions.md). Retain autonomous
  inserts. A surviving log alone cannot rule out a commit of caller work.
  Verify that a real application row can still be rolled back, a savepoint
  survives a failed log insert and exactly the accepted log persists.
- **Logging attempts.** Clear the previous ID before evaluating filters in
  procedure and function calls. A skipped call and a failed insert both
  return no ID. Distinguish them through session diagnostics. Contain internal
  errors before the insert too, including errors in scope normalization.
- **Logging state.** Initialize diagnostics once per public call. Use
  private persistence and timer helpers internally. Keep direct
  `ins_logger_logs` calls independent. Remove constant conditions and
  the legacy sequence lookup through DUAL.
- **Eligibility and storage.** Document accepted level inputs per API.
  A threshold admits multiple levels. The direct insert bypasses both
  filters, but persistence can still fail. Test the returned ID, reference
  override and failure diagnostics. Describe the shared 4,000-byte stack
  budget and the error code and reference exposed by both recent views.

### Caller identity and error codes

- **Caller location.** Parsing formatted stack text relied on line layout.
  Use structured `UTL_CALL_STACK` traversal. Extend procedure-name capacity
  and preserve the useful suffix when a multibyte caller name exceeds the
  column size. Check caller lookup with optimization level 3 and handle
  unavailable DBMS_OUTPUT, oversized stacks and errors logged outside a
  handler.
- **Two error codes.** Save the application's SQLCODE at entry to log_error.
  Expose it on the row, the two recent-log views and the callback record.
  Retain explicit text and use SQLERRM for omitted text in a handler. Leave
  old rows unchanged. Record internal failures separately without error text,
  parameters or additional log writes for failed main inserts.
- **Exception propagation.** A logging example should preserve the caller's
  exception. Give each procedure a matching scope, log its parameters and
  re-raise the original error. Test failures as a writer and verify the
  scope and code through a separate reader. Restore the batch session's
  previous client identifier on either exit path.

### What the error plugin receives

- **Plugin compatibility.** Retain the preference name `PLUGIN_FN_ERROR`.
  Its callback is a procedure. Use that term in validation messages as
  well as the documentation. The error number and accepted names stay
  unchanged. Consumers matching the old error text should update their checks.
- **Problem.** The insert moved messages over 4000 bytes to EXTRA, but
  LOG_ERROR rebuilt the callback argument from its input. It regenerated
  the timestamp and passed the earlier CLOB alongside the placeholder.
  A plugin could therefore miss the message it was meant to report.
- **Decision.** In builds with error plugin support, use INSERT RETURNING
  to fill a local REC_LOGGER_LOG in the declared field order. The explicit
  list works with upgraded tables whose physical column order differs.
  Oracle returns the stored timestamp and CLOB in the same statement.
  This avoids a second read, duplicate normalization and a second clock
  sample. The public record and procedure signatures stay unchanged.
- **Lifetime.** Publish the record only after the outer LOG_ERROR commits.
  Ordinary writes, low-level inserts and nested errors cannot replace the
  active callback argument. A rejected insert never dispatches a callback.
  Keep callback execution outside the insert transaction so its failure
  cannot roll back the log row.
- **Cost.** When plugin support is compiled in, the shared insert returns
  the fields even for other levels. This keeps one insert statement. The
  default build omits RETURNING. Include this cost in the plugin performance
  checks for [stack capture and dispatch](#stack-capture-and-error-plugin-costs).
- **Verification.** Compare all 17 fields at callback entry, including
  nulls and full CLOB contents. Independently check the stored message at
  the byte boundary, with multibyte overflow and with an existing CLOB.
  Exercise recursion, failed callbacks and strict propagation.
- **Recursive plugin IDs.** A nested log or diagnostic could overwrite
  the outer ID. Restore it when leaving the callback, including on failure.
  Nested calls still expose their own IDs inside the plugin. Earlier tests exercised
  both paths in the former context and fallback builds. See [ADR-0020](ADR-PLSQL-LOGGER-0020-isolate-logging-failures.md).

### What happens when a callback fails

[ADR-0020](ADR-PLSQL-LOGGER-0020-isolate-logging-failures.md) revises the
plugin failure policy. It consolidates the earlier failure and callback decisions.

- **Propagation.** A callback failure used to escape into application
  code and could replace the exception being handled. Keep synchronous
  delivery, isolate callback work in an autonomous transaction and make
  propagation a session opt-in. Preserve the original plugin exception
  when reporting a failure and restore the outer ID on both paths.
- **Why the second ERROR row returned.** An intermediate implementation
  removed diagnostic inserts to prevent recursion. Callers that never read
  the session status could then miss a permanently broken plugin.
  Restore the 3.1.1 diagnostic through the private persistence path.
  It attempts one extra ERROR row with the plugin name, error, original
  scope and `Logger.id` in EXTRA. It never dispatches the plugin or
  replaces the main ID. A failed main insert still produces session
  diagnostics only. `tests/logger_regression_test.sql` checks the extra
  row, the outer ID and the original exception in strict mode.
- **Cancelled plugin calls.** ORA-01013 skips every PL/SQL handler, so the recursion guard
  stayed set. The guard now counts only while `RUN_PLUGIN` is on the call stack.
  Checked by hand with Ctrl+C on Oracle Free, because a test cannot cancel its own call.
- **Optimizer behavior.** The guard depends on a visible call frame.
  Disable inlining of `run_plugin` so higher optimization levels keep it.

### Plugin selection and delegated administration

- **Authority.** Logger invokes the error callback with the installation
  owner's privileges. A valid procedure name proves nothing about who
  should select it. With support already compiled in, the next error
  can use a changed preference without a configuration step. Require an
  owner session for every PLUGIN_FN_ERROR change, including NONE. Keep
  delegated level and retention controls available. Upgrades preserve the
  configured plugin and PROTECT_ADMIN_PROCS value. Move any delegated
  registration step to the owner before upgrading.
- **Configuration and grants.** Check the session against the definer
  before LOGGER_CONFIGURE issues DDL, even if an operator granted EXECUTE.
  VALIDATE_LOGGER already checks the owner. Keep the existing migration
  of UPDATE on LOGGER_PREFS and DELETE on LOGGER_LOGS. Other grants may
  support local workflows, so list them and remind the owner to review
  remaining write access.
- **Plugin names.** 3.1.1 also called quoted names and names with a database link.
  Accepting them again would weaken the check against injected code. The regular installer
  refuses such a value before the first DDL instead of letting every callback fail.
- **Identifier length.** A 3.1.1 owner could store a plugin name with a
  129-byte part. The upgrade and validation succeeded, but the first
  callback failed with PLUGIN_FAILED and ORA-20000. Match the runtime
  limit of 128 bytes per ASCII identifier before the regular installer
  changes objects and before validation recompiles them. A qualified
  name can still use the full 255 bytes. Leave object resolution to
  invocation so deployments can install the callback separately. No-op
  skips this check because it never calls the plugin. Switching back to
  the regular package checks the stored name again.
- **Letter ranges.** `[A-Z]` follows `NLS_SORT` and misses T to Y in Estonian. The patterns
  for plugin names list the letters.
- **Targeted evidence.** Oracle Free 23.26.3 accepted owner configuration
  and ordinary delegated changes. Consumers with explicit EXECUTE grants
  could neither change the callback nor run either configuration procedure.
  Manual INSERT and UPDATE grants on LOGGER_LOGS survived post-installation.
  SQL*Plus 23.26.3 and SQLcl 26.2 passed nested path and missing-file checks.
  SQLcl passed 94 regression checks and skipped the FGA probe without its
  grant. SQL*Plus exercised all four cleanup failures in a disposable schema.

## Access and configuration

A single installation can serve many schemas. The right to instrument an
application, the right to read its logs and the right to change global
policy have different consequences.

[ADR-0004](ADR-PLSQL-LOGGER-0004-deploy-one-schema-with-optional-consumers.md) · [ADR-0013](ADR-PLSQL-LOGGER-0013-route-preference-writes-through-the-api.md) · [ADR-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md)

### Separating writers and readers

- **Replacing broad grants.** Earlier scripts replaced legacy UPDATE and
  DELETE grants with READ. Handling one grant at a time let migration
  continue after a failure, but a write grant alone never established that
  its holder could see the data. A partial migration could also look
  successful. Quote grantees, report failures and make read access explicit.
- **Consumer grants.** Split the combined script into package, log and APEX
  permissions. Existing readers keep their rights. Inventory object grants
  before removing legacy preference UPDATE and log DELETE.
- **DELETE grants.** Every installer run revoked DELETE on LOGGER_LOGS, so a local archive
  job failed after the next installation. Only an upgrade from 3.x revokes it now.
  The no-op installer leaves grants alone. A new schema is the clean way to no-op.
- **Consumer privileges.** A variable declared with LOGGER_LOGS.SCOPE%TYPE
  requires access to the table at compile time. Use local VARCHAR2(1000)
  scopes and NUMBER IDs in writer examples. This keeps the public API stable
  and lets applications compile against the package with EXECUTE alone.
  Supply the sample package specification and remove the dependency on EMP.
- **Provisioning.** A failed CREATE USER could previously leave ALTER USER
  targeting an existing account. Create the complete account in one DDL,
  then grant privileges together. Check consumer synonyms before replacing
  any and reject ambiguous grant targets. Review partial grants after an
  error because each successful DDL commits independently.

### Global protection and temporary overrides

- **Global defaults.** An early revision set `PROTECT_ADMIN_PROCS` to
  FALSE to simplify single-schema deployments. Shared installations would
  then let every consumer change global levels and purge logs. Restore
  TRUE for missing settings and preserve explicit choices on upgrade.
  Check the login against the definer, since an installation preference
  or a client label can change. Explain authorization failures without
  suggesting a command the caller cannot execute. See [ADR-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md).
- **Client levels.** Initially the application could set a temporary
  override. Extending owner protection to setting, removing and cleaning
  up overrides broke the 3.1.1 debugging workflow. Allow any package
  consumer to manage them again. All sessions using the same identifier
  share its settings, including sessions in other schemas.
  This preserves application control without adding a separate preference.
- **PROTECT_ADMIN_PROCS.** 3.1.1 treated every text except TRUE as FALSE, the fork
  treats every text except FALSE as TRUE. The installer refuses other texts before
  the first DDL instead of guessing what the owner meant.
- **Client defaults and expiry.** Split the global preference cache from the
  client row cache. An omitted call-stack flag snapshots the system default
  on insert and update. Recheck the deadline on use so delayed jobs and
  cached contexts cannot extend access. Delete expired rows in one conditional
  statement to avoid removing a concurrently renewed override by ID.
- **Level reporting.** A global `set_level` ignores `p_include_call_stack`
  but reported it as if it had been applied. Report the flag for client
  overrides only. Applying it globally would change behavior.
- **Immediate expiry.** Under load, two SYSDATE reads straddled a second
  boundary. A zero-hour override then violated the constraint requiring
  expiry at or after creation (ORA-02290). Capture one timestamp for both
  columns on insert and update. Check that zero expires at creation.

### Checking committed administrative settings

- **Reason for the change.** OraOpenSource Logger 3.1.1 and PL/SQL Logger
  27.1.0 both used a cached preference to decide whether administration
  was delegated. After the owner restored protection, an old value could
  keep the earlier delegation in effect. Installations that always kept
  protection enabled did not have this exposure.
- **Decision for 27.1.1.** Read the committed setting in an autonomous
  transaction for administrative checks and for the corresponding line
  in `status`. An uncached query alone still sees the caller's snapshot.
  Missing settings continue to restrict administration to the owner.
  Keep `get_pref` transaction-aware so the writer can read pending changes.
- **Cost and verification.** Isolated autonomous reads took about 12–13 µs
  on 19.33 EE, 23.26.4 EE and 19.33 SE2. This query adds no work to normal
  log calls. The delegated administration test checks an older transaction
  and the following one. The status test changes the preference without
  committing and checks that the display still reflects the committed value.

### Preference writes and transaction visibility

- **One write path.** Route system settings through `set_pref` and check
  administration rights there. A writable guard could let callers bypass
  validation. Hide it behind a read-only function, correct the trigger's
  reference and clear the guard on exceptions. Key the merge by type and
  name so custom settings stay independent. The API also validates plugin
  names before dynamic invocation and treats NONE as disabled.
- **Preference visibility.** Separate the active client's level and stack
  setting from the global defaults. Ordinary preference changes participate
  in the caller's transaction. LEVEL delegates to autonomous `set_level`.
  Preserve that behavior for existing deployments. Test it with an independent
  transaction and a rollback to a caller savepoint.
- **Exact spelling.** Under linguistic comparison, two client identifiers
  could match, raising ORA-01422 and losing the entry. Compare identifiers
  in binary form. Preference names differing only in accents also collided.
  Accepting a spelling such as `true` or `DÉBUG` and storing it unchanged
  broke purge and installation in other sessions. Store canonical system
  values. Global lookup, purge and `set_level` ignore similarly spelled
  custom types such as `LÓGGER`. Generated scripts set `NLS_COMP=BINARY`
  once for the session.

### Recovering missing preferences

- **Configuration diagnostics.** Identify missing LOGGER_DEBUG during
  configuration. Show missing global LEVEL and client expiry in status
  even under a client override. Check the stored positive integer default
  only when a client needs it. Explicit fractional hours and immediate
  expiry (zero) remain valid. Reject negative durations before writing.
  Validation reports disabled triggers without enabling them. Sequence
  exhaustion is a persistence failure with the original Oracle code.
  An arbitrary minimum MAXVALUE would not establish remaining capacity.
- **Failure.** An owner can delete LOGGER.LEVEL directly. Normal log calls
  without an active client override then fail the level check. The global
  setter used UPDATE and wrote a success message even if no row matched.
  SET_PREF delegates LEVEL to the same setter. STATUS displayed the gap,
  but VALIDATE_LOGGER checked only the numeric values in existing rows.
- **Repair.** Use MERGE for an authorized global level change. The caller
  supplies the intended value, so both APIs can restore the row without
  guessing a policy. Preserve the autonomous transaction and the existing
  success log after DML. Client-specific changes affect only their target.
  Normal reads and log calls continue to leave missing settings untouched.
- **Validation.** Before recompilation, report all missing LOGGER keys
  seeded by the regular installer in one ORA-20041. Keep the required list
  aligned with the seed rows in tables/logger_prefs.sql. Per-level retention
  overrides and client settings are optional. A validator cannot reconstruct
  retention policy, plugin selection or administrator intent. Leave repair
  to an explicit setting change or a regular reinstall. The presence check
  runs only in VALIDATE mode so a regular install can seed missing rows,
  a fresh no-op install can omit them and uninstall remains available.
- **Verification.** On Oracle Free 23.26.3, SQL*Plus and SQLcl removed each
  required row separately and checked the diagnostic, unchanged data and
  surviving savepoint. Both global setters restored LEVEL across caller
  rollback. A client change left it absent. Also check a committed deletion
  of three rows, one combined diagnostic and a regular reinstall. Exercise
  status, client overrides, transaction isolation and level-dependent purge.

## Preference caching

The fork first reduced the privileges needed for the global application
context. Transaction tests then exposed a problem that privilege changes
could never fix. The final implementation uses the database result cache
and does not maintain a second copy of the preferences.

[ADR-0008](ADR-PLSQL-LOGGER-0008-cache-preferences-with-graceful-fallback.md) · [ADR-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md)

### Why the global application context was retired

- **Restricted schemas.** The fork first compiled a table lookup for
  owners without CREATE ANY CONTEXT. It skipped context operations when
  the flag was undefined and included client identity in the result-cache
  key to prevent one client's answer leaking to another.
- **Imports.** A schema import could leave the namespace behind.
  `logger_configure` initially recreated it where permissions allowed.
  Owners sharing a name prefix and pre-existing bindings required collision
  checks. The installer had to avoid rebinding another owner's namespace.
- **Refresh cost.** Rechecking the table on every suppressed call was
  expensive. Throttling that check delayed discovery of missed invalidations.
  Rollback and concurrency tests led to a single lookup path.
- **Transaction visibility.** The trigger cleared a
  shared namespace before the preference transaction ended. On a cache
  miss the writer could publish its pending value. After rollback, another
  session ran plugin B although the table selected A. In the other direction,
  a reader could repopulate the old stack setting between UPDATE and COMMIT.
  Neither problem required RAC. Periodic refresh covered only a suppressed
  level decision. Adding more refresh calls would still leave a window for
  incorrect callbacks and would add work to every logging gate.
- **Replacement.** Use the PL/SQL function result cache for the numeric
  global level. Convert the stored name only when computing the result.
  With a client identifier, keep the existing row lookup and check expiry
  on every call. Stack capture and plugin selection use `get_pref`.
  Pending edits affect the caller. A rollback restores the old selection
  but cannot reverse an autonomous callback. Keep the validation trigger,
  remove its context reset, and remove context writes, the refresh clock
  and both runtime branches for maintaining a second cache.
- **Compatibility.** Keep `null_global_contexts` and debug-only
  `save_global_context` as inert procedures. Retain the namespace constant
  for source compatibility. Mark all three with `pragma deprecate`.
  Existing contexts and CREATE ANY CONTEXT grants stay untouched. Installer cleanup
  follows separately. See [ADR-0008](ADR-PLSQL-LOGGER-0008-cache-preferences-with-graceful-fallback.md).
- **Measurement.** The baseline still used the context and already read
  the purge policy from a single committed snapshot.
  Compare its global application context and its fallback for installations
  without a context against the prototype that caches the numeric level.
  Run SQL*Plus on Oracle Free 23.26.3 with APEX, debug and plugins disabled.
  Rotate the three variants over three sessions each.
  Report median microseconds per operation. The first
  three workloads used 100,000 iterations each. The last used 10,000
  checks after an uncommitted custom preference write.

| Workload | Context | Previous fallback | Numeric prototype |
| --- | ---: | ---: | ---: |
| Suppressed DEBUG check | 5.59 | 6.70 | 3.16 |
| Suppressed log call | 5.97 | 7.06 | 3.59 |
| Suppressed timer pair | 20.38 | 22.96 | 16.25 |
| Suppressed check with pending preference DML | 5.68 | 19.35 | 16.02 |

Four concurrent sessions ran 80,000 suppressed log calls each, twice per
variant. Median session time per call was 8.08 µs with context and 6.57 µs
with the prototype. A separate prototype run with result cache bypassed
took 15.55 µs per suppressed call. Stored inserts varied too much to infer
a speedup. One control run of the integrated body measured 3.73 µs per
suppressed log call. These are local observations, with no 19c or RAC data.

- **Verification.** Test committed level changes in both directions
  without trigger help, stack rollback and a reader before commit,
  plugin disable and rollback, client expiry, and deprecated calls on
  regular, debug and generated no-op builds. Repeat the session checks
  after dropping the test namespace and revoking CREATE ANY CONTEXT.

### Removing privileges without breaking legacy callers

- **Privileges.** After the runtime change, creating an application
  context served no Logger operation. Remove CREATE ANY CONTEXT from
  `create_user.sql`, the installer preflight and the shared test admin
  prerequisites. A schema owner can still need that privilege for other
  applications. Logger leaves existing CREATE ANY CONTEXT grants alone.
- **Configuration.** Remove namespace creation, binding checks and the
  deprecated reset call. `logger_configure` derives APEX, debug and plugin
  flags on the target and replaces stale flags on both package units.
  Keep the preference trigger recompile because its package dependency
  survives. Remove the constant-false `Using Context` status field. A
  database-level namespace can outlive a schema, so the generated
  uninstaller leaves all bindings alone.
- **Legacy exception.** Only the local, unchanged 3.1.1 fixture requires
  CREATE ANY CONTEXT. Its installer uses CREATE OR REPLACE on a truncated
  name. Before starting scenario A, check for a conflicting binding and
  grant the privilege only to that fixture owner. In combined A/B runs
  verify the original binding survives. Never infer ownership of other
  namespaces from the current schema name.
- **Verification.** Build with a newly provisioned owner, exercise the
  generated regular and no-op installers and verify the SQL contains no
  context setup. Repeat installation with a pre-existing grant. Simulate
  imported LOGGER_CONTEXT flags, repair them with `validate_logger` and
  toggle debug mode. Verify a foreign binding and an existing grant survive
  reinstallation and uninstall.
- **Source compatibility.** Compile a caller against the original 3.1.1
  specification and recompile the same source after upgrade. Keep the name
  constant and the reset procedure even though the two namespace formulas
  can yield different names. The constant alone cannot identify everything
  that an older installation created. With warnings enabled the references
  produce PLW-06020. The deprecated debug writer must leave the context
  and the caller's savepoint untouched.
- **Scope of removal.** Application contexts can outlive schema objects.
  Automatic removal would force broad privileges on the installer and
  could affect another schema sharing a prefix. Ship a separate DBA script
  with a read-only default. Derive and deduplicate the 23-character and
  121-byte candidates. Require matching owner, package and global access
  for every present candidate before any drop. Reject an installed spec
  without the new deprecation marker. Recheck each binding because DDL
  commits separately. Operators must exclude concurrent changes.
- **Privilege ownership.** Logger cannot infer which other applications
  need a legacy grant. Leave that review to the DBA independently of
  namespace cleanup. See [the operating procedure](../upgrade.md#optional-dba-cleanup).
- **Verification.** Exercise the original signatures, positional calls,
  retained timestamps and SCNs, debug calls, conflicting bindings, repeat
  execution and logging after cleanup. Verify the archive carries the exact
  script and never invokes it from the install or uninstall path.
- **Upgrade guidance.** Distinguish retained CREATE ANY CONTEXT privileges
  from revoked legacy UPDATE and DELETE object grants. Retire instructions
  to test separate context configurations.

### Measuring the integrated cache

The fresh smoke test and the former NC suite exercise the same installer
now that Logger never binds a context. Keep the full owner and consumer
suite in B. Revoke CREATE JOB after provisioning and check effective
privileges before installing. This covers deployment without optional
scheduler or context privileges. A alone loads 3.1.1 and verifies its
original binding after uninstall. Neither scenario depends on the order
of execution, so both can share one archive and run concurrently.

Keep NC as an alias for B and AB for both scenarios. Only cleanup reads
the former third owner from older manifests. A new environment must never
infer an extra account to drop from a prefix.

**Measurements.** SQL*Plus on Oracle Free 23.26.3, restricted owner,
installed twice from the SQLcl build with legacy context cleanup moved
to a separate DBA script. This build used
the integrated numeric level cache and no longer provisioned an application
context. Both columns use the same implementation with the result cache
either enabled or bypassed. The table shows median
microseconds per operation across three fresh sessions per cache mode.
Each session ran 5,000 warm-up checks. The first five cases used 100,000
iterations each, the remainder 10,000. The client cases check DEBUG
against the global level indicated below. The active override sets ERROR.
See the [measurement scripts and setup](../../tests/README.md#performance-tests).

| Operation | Cache enabled | Cache bypassed |
| --- | ---: | ---: |
| DEBUG check allowed | 3.36 | 14.71 |
| DEBUG check denied | 3.45 | 14.94 |
| Suppressed log call | 3.88 | 15.27 |
| Suppressed timer start and stop | 16.61 | 40.78 |
| Client without override, global ERROR | 9.01 | 39.65 |
| Denied check after uncommitted preference write | 15.36 | 14.91 |
| Client without override, global DEBUG | 9.25 | 39.65 |
| Active override, global DEBUG | 8.30 | 21.19 |
| Expired override still present, global DEBUG | 9.46 | 34.08 |

After restoring the cache, two batches of four concurrent sessions each
ran 80,000 suppressed calls per session after 1,000 warm-up calls. The
median across eight sessions was 6.83 µs per call. The table stayed at
60 rows throughout the before/after checks.

**Decision.** Keep the numeric level cache. Ordinary suppressed calls and
the parallel workload remain close to the numeric prototype. An open write
to LOGGER_PREFS costs about as much as explicit cache bypass, materially
more than the earlier context measurement (5.68 µs). Keep transactional
visibility and avoid a second invalidation mechanism. Applications that
change preferences should keep those transactions short. These local
observations set no timing thresholds and do not cover 19c, ADB or RAC.

- **Cache evidence.** The performance probe writes an unrelated preference.
  That measures lookup cost during DML but cannot show which version of
  LEVEL a session reads. Use two persistent SQL*Plus sessions against an
  idle disposable owner. Wait for each statement to finish before issuing
  the next read. Check both the text preference and the numeric DEBUG and
  ERROR gates. Disable the trigger for direct updates, then enable it for
  deletes. The probe recreated LEVEL after a committed delete because
  SET_LEVEL could only update an existing row at the time.
  [SET_LEVEL now restores a missing row](#recovering-missing-preferences).
- **Observed behavior.** With the result cache enabled and again under
  bypass on Oracle Free 23.26.3, the writer saw its pending change while
  the reader kept the committed value. Rollback restored the original
  decisions. Commit made the change visible to both sessions, including
  denial of both levels when the row was missing. A simulated failure
  after the committed delete also restored DEBUG and the trigger. Keep
  cache administration outside the test. Repeat separately on 19c.
- **Standard Edition 2** has no PL/SQL function result cache. Name the cost of a
  suppressed call in the upgrade guide. A second cache for one edition was rejected.
  On 19.33, bypassing the cache on Enterprise Edition matched Standard Edition 2
  within about 3%. Standard Edition 2 also creates segments immediately, so an unused
  table already costs reads there.

### Shared cache and transaction isolation

- **Evidence.** A separate PL/SQL function reading one ordinary table
  reproduced stale results after a concurrent commit. On Enterprise Edition
  19.33 and 23.26.4 and Free 23.26.3, a SERIALIZABLE reader could affect
  later READ COMMITTED sessions. Direct table reads after the transaction
  and uncached controls returned the current value. The stale result did
  not recur with session bypass or on SE2 19.33 without a result cache.
- **Trade-off.** Keep cached level checks and ordinary preference reads.
  Removing the cache would charge every instrumented call for a condition
  seen under particular transaction timings. Document the
  [operational limit](../operations.md#preference-visibility) and separate
  [administrative decisions](#checking-committed-administrative-settings)
  from those lookups. Logger does not change session-wide cache settings.

## Installation and recovery

An upgrade starts with existing data, jobs, grants and application code.
Oracle commits DDL independently. Each step therefore needs enough
information to recognise a compatible installation and resume after
interruption without treating an unrelated object as Logger's own.

[ADR-0003](ADR-PLSQL-LOGGER-0003-use-conditional-compilation-for-deployment-variants.md) · [ADR-0005](ADR-PLSQL-LOGGER-0005-use-rerunnable-state-aware-installation.md) · [ADR-0016](ADR-PLSQL-LOGGER-0016-install-package-before-dependents.md) · [ADR-0023](ADR-PLSQL-LOGGER-0023-check-object-identity-before-ddl.md)

### Installing the real package before its dependents

- **Former bootstrap.** An old or invalid trigger could reject the DML
  needed to upgrade its own table. The installer dropped it before migration
  and used a temporary LOGGER package to satisfy its new dependencies.
  Probing for the required member covered older specs but also allowed an
  unrelated probe failure to replace a working package. An interruption could
  leave a placeholder. [ADR-0016](ADR-PLSQL-LOGGER-0016-install-package-before-dependents.md) supersedes this bootstrap strategy.
- **Preference installation and recovery.** See [ADR-0016](ADR-PLSQL-LOGGER-0016-install-package-before-dependents.md).
  Eliminate the placeholder package in both variants. Delaying the triggers
  and terse view until after the real package removes the need to probe or
  overwrite the legacy API during table work. Fresh installs use the final
  key immediately. Distinguish an old key from an absent key so a retry
  after DROP can finish. Verify the 3.1.1 source survives table migration,
  then test both intermediate key states explicitly. Keep the application
  offline through validation because DDL can still invalidate dependents.
- **Order matters.** Existing rows needed valid values before new mandatory
  constraints could be enabled. Moving sequences out of the table scripts
  originally placed them first. Creating the tables first lets a retry
  associate each sequence with its table. During removal, ignore only
  the expected missing-object errors.
- **Indexes and sequences.** A name-only test could skip the log, reference
  or snapshot index. Share one definition across preflight, creation and
  validation. Reuse an equivalent index. A cached LAST_NUMBER cannot establish the
  next ID. Spend one NEXTVAL per populated table on installation to detect
  drift, accepting gaps even when the script later stops.
- **Sequence check on RAC.** Without `ORDER` each instance has its own cache, so NEXTVAL can
  be below the highest ID. There the check falls back to `LAST_NUMBER`. This is untested
  because the project has no RAC.
- **Scalable sequences.** `ALTER SEQUENCE ... SCALE` puts the instance and SID in front of each
  ID to spread index inserts. The next ID can then be below the highest one although the
  sequence is intact, and the check refused the upgrade depending on the SID. 3.1.1
  accepted such a sequence. Skip only the comparison with the highest ID.

### Recognising compatible objects

- **Owner and object identity.** See [ADR-0023](ADR-PLSQL-LOGGER-0023-check-object-identity-before-ddl.md).
  CURRENT_SCHEMA alone does not grant owner authority. Require a matching
  login and stop standalone scripts on SQL errors. Check the table behind
  each trigger and constraint before touching legacy definitions. Retain
  recovery from a missing preference PK and the old single-column key.
  Check object types, source markers, view sources and required columns.
  Check external foreign keys before uninstall and drop the child first.
- **Failure.** An extra mandatory column could pass every structural check
  while each Logger insert failed with ORA-01400. Failure isolation then
  returned a null ID and INSERT_FAILED. Checking only the columns Logger
  supplies missed the reason the row could not be stored.
- **Decision.** Reuse the column names already checked by the shared schema
  guard. Inspect remaining user-defined columns in USER_TAB_COLS, including
  invisible ones. Apply this to log rows, APEX snapshots, preferences and
  client overrides because each write path names its own columns. Keep
  the migration rules for known columns such as SCN. Run the check before
  DDL in both installers and before recompilation in VALIDATE_LOGGER.
  Leave uninstall available for a schema that cannot accept inserts.
- **Boundary.** A default can be present in the dictionary and still be
  a literal NULL or empty string. Inspect DATA_DEFAULT in PL/SQL without
  executing it. Allow identity, virtual and nullable columns. Require an
  explicit default for other mandatory extensions even if a trigger might
  supply a value. Static inspection cannot prove an arbitrary expression
  or trigger succeeds for every row.
- **Verification.** Keep real writes in the disposable integration test.
  A production probe could fire triggers, consume sequence values or cause
  external effects that rollback cannot undo. The test reproduces the
  failed insert, checks the named conflict and verifies stored values
  after repair.
  On Oracle Free 23.26.3 the SQL*Plus guard suite passed all 46 checks.
  A separate SQLcl run confirmed that reinstall repaired legacy SCN
  nullability without consuming the custom default sequence. Uninstall
  still succeeded after the regular installer rejected a required column.
- **Ownership check.** See [ADR-0023](ADR-PLSQL-LOGGER-0023-check-object-identity-before-ddl.md).
  A purge job that archives first blocked the upgrade, although the installer never
  changes an existing job. Check actions only before removal. Accept an unvalidated
  current level check and a renamed foreign key of the APEX items.
- **Wider indexes.** Accept Logger indexes with further columns at the end. They
  serve the same queries, and 3.1.1 only compared the name.
- **Ownership check.** Accept renamed or unvalidated primary keys on the log tables,
  `NUMBER(18)` and wider IDs, job arguments and other users of the log sequence.
  Uninstall still refuses to drop a sequence that other objects use.

### Partitioning and removal

- **Partitioned log tables.** Oracle refuses to drop a partition while the foreign
  key of the APEX items is enabled, also with 3.1.1. Owners who retire partitions
  therefore changed that key or the primary key, and the ownership check rejected
  both and any subpartition. Accept them and create missing indexes as local.
- **Interrupted removal.** Drop the sequences before the tables. Otherwise
  ORA-00054 can leave an orphan sequence that prevents the next ownership
  check from recognising the installation. Keep checks for external
  dependencies before removing either object.
- **SQL*Plus uninstall generation.** SQL*Plus stopped at a semicolon
  inside the multiline quoted Scheduler block and raised ORA-01756.
  PROMPT stripped the trailing semicolons. Concatenate complete lines
  with `chr(10)` instead. Keep the dictionary queries for
  object lists and evaluate job existence only at uninstall time.

### Compiling the right package for each target

- **One source for several environments.** The database selects optional
  features. Moving no-op generation into the installation tooling kept the
  source in one place. Fail the build on preprocessing errors and validate
  both the generated no-op and uninstall scripts against a real schema.
  Numeric version components let clients compare the installed version.
- **Guard modes.** A space in a declaration could make the former text
  substitution silently leave INSTALL in the CREATE, NOOP, UNINSTALL or
  VALIDATE path. Require a unique mode placeholder in each guard template.
  Check the rendered declarations in execution order in all three scripts
  before running them. A missing, extra or misplaced guard stops the build.
- **Stored validation.** Splitting validate_logger at a line spelling
  `begin` made indentation significant. Replace one explicit insertion
  marker inside the procedure. Require one final SQL client slash per guard
  source. Omit it only for nested PL/SQL. The contract test changes markers,
  delimiters and modes in a disposable copy and checks that broken builds
  produce no release. Formatting changes alone still build.
- **Switching to no-op.** Keep one table migration for both installers.
  Skipping it would leave legacy fractions with different meanings depending
  on the installation path. Invalid values stop the switch before replacing
  the active package. Positive fractions round up once, unrelated text is
  preserved and runtime no-op calls leave settings alone. Check the stored
  rows both during no-op operation and after the regular package returns.
- **Debug interface.** A generated no-op body has already passed through
  conditional compilation. A later `validate_logger` can expose debug
  declarations in the specification but cannot bring discarded definitions
  back. On Oracle Free this produced ORA-24344 with PLS-00323 for
  `save_global_context` and `format_timer`. Keep both implementations
  in the body and control public visibility in the specification. The
  context writer still does nothing in a no-op installation. This keeps
  existing debug callers working without adding a regular public API.
- **Reconfiguration.** After a change to the package interface, a static
  call from `logger_configure` into the newly compiled package raised
  ORA-04068 even on a fresh connection. The context reset temporarily used
  dynamic dispatch and propagated real errors. Retiring the context removed
  that call entirely. The configuring procedure needs no self-repair.
  Recompilation can still discard package state in other sessions.
- **Compiler flag.** `logger_no_op.sql` sets a session compiler flag. Running
  `logger_install.sql` in the same session compiled empty preference and
  APEX item triggers and still reported a valid installation. Direct writes
  could then store an invalid LEVEL, and item snapshots failed with ORA-01400.
  Reset the flag in the installer. `validate_logger` compiles both triggers
  without it, which also repairs affected installations.
- **Level constraint.** Every installation dropped and added
  `LOGGER_LOGS_LVL_CK`, which validated all rows. Keep an enabled, validated
  constraint with the current definition.
- **Documented, not changed.** Client override deadlines keep the host clock
  described in [ADR-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md). Maintenance jobs stay after a switch to no-op.
  A direct uncommitted change to the LEVEL row deadlocks with `set_level`.
- **Client level constraint.** Keep an unchanged
  `LOGGER_PREFS_BY_CLIENT_ID_CK1` on reinstall, as for `LOGGER_LOGS`.

### Recovery and database transport

Two readers without project knowledge followed the installation and upgrade
guides from the release ZIP.

- **Reliable deployment failures.** In 27.1.0 SQL*Plus could treat
  ORA-24344 from recompilation as a warning and exit successfully despite
  an invalid trigger. In 27.1.1 `validate_logger` catches only that diagnostic,
  checks the final object states and raises an application error naming
  objects that remain invalid. Other errors still propagate. The installer
  guard test verifies the message and a failing process exit.
- **Upgrade guide.** Add numbered steps and the way back to 3.1.1 with Data Pump.
  The return was tested on 19.33 and 23.26.4 with a plugin and an application schema.

- **Upgrade cost.** An upgrade from 3.1.1 with 2 million rows took 13 seconds
  on 19.33. Row count and content hash were unchanged. The only read of the
  whole table was the index on `REF_ID`, 0.8 seconds. The earlier claim that
  every upgrade validates the level constraint was wrong for 3.1.1.
- **Full tablespace.** Checked once on 19.33 and 23.26.4. The caller continued
  and Logger reported `INSERT_FAILED` with ORA-01691. `purge_all` failed with
  the same error until the data file grew. The delete is unchanged from 3.1.1.
- **Data Pump.** Checked once on both versions with a schema remap. After
  `validate_logger` the rows, preferences, override, jobs and write protection
  were intact and no reference to the source schema remained.

## Time and retention

New timestamps have a known time basis. Historical ones may not. That
difference affects which rows operators see and which rows maintenance
can delete. Each purge must apply one committed policy.

[ADR-0007](ADR-PLSQL-LOGGER-0007-store-log-timestamps-in-utc.md) · [ADR-0010](ADR-PLSQL-LOGGER-0010-enforce-retention-with-database-scheduler-jobs.md) · [ADR-0017](ADR-PLSQL-LOGGER-0017-validate-levels-before-purge.md)

### From automatic conversion to operator choice

- **Recovering an interrupted conversion.** An early installer recorded
  progress to prevent a retry from shifting timestamps twice. The resume
  query also had to work in SQL without a PL/SQL-only constant.
  Restartability still could not tell us the source zone of a legacy row.
- **UTC history and maintenance window.** See [ADR-0007](ADR-PLSQL-LOGGER-0007-store-log-timestamps-in-utc.md). Write only
  UTC. Leave all existing timestamps in place. The database cannot recover
  an offset absent from a plain historical timestamp. A permanent per-row
  mode would complicate reads and purge. Operators who need accurate old
  times can preview and apply a one-time conversion in a known zone. Use
  the last legacy ID recorded before new writes, since the installer itself
  can log. Prefer one [application maintenance window](../upgrade.md#plan-an-application-maintenance-window)
  for both operations. End active measurements and reconnect after package
  replacement. Clock changes during a measurement remain a separate concern.
  Check preservation on upgrade and rerun, then verify conversion and rollback
  separately.
- **Ambiguous local times.** The first optional script tried to reject
  overlaps for named zones. ADB Free refused ERROR_ON_OVERLAP_TIME even
  with ALTER SESSION. Moving the check into the conversion block prevented
  an interactive client from continuing after that failure. Fixed offsets
  have no overlaps, but one offset cannot represent an entire region across
  seasons. Tests used synthetic history, rollback and an inclusive ID cutoff.
- **Repeated autumn hour.** One entry from this hour stopped the whole UTC
  conversion. Drop the overlap check that the first release preparations added.
  Local times without an offset are imprecise by nature, which is the reason for
  storing UTC. The script now reads the hour as standard time. Named zones no
  longer depend on ERROR_ON_OVERLAP_TIME, which ADB Free refuses.

### Displaying the time operators expect

- **Stable projections.** Explicit view columns keep application extensions
  out of the public result. Matching timestamp types in the recent-log
  predicates avoids implicit conversions between database and session
  time zones.
- **View times.** See [ADR-0007](ADR-PLSQL-LOGGER-0007-store-log-timestamps-in-utc.md).
  The recent-log views converted to DBTIMEZONE. 3.1.1 showed SYSTIMESTAMP. Both
  differ if the server runs in local time and DBTIMEZONE is UTC. Use the current
  offset of the server. The session time zone was rejected, because existing
  monitoring would depend on its client.
- **Elapsed age.** A UTC timestamp compared to a local clock
  skews age. Pass a UTC reference in the terse view and retain the existing
  one-argument date formatter default. This changes presentation only.

### Retention rules and validated inputs

- **Retention.** Different severity
  levels need different retention periods. Let each configured duration
  override the common fallback. Restore the minimum-level gate so setting
  a duration alone cannot expand the eligible set. Normal purge excludes
  PERMANENT. See [ADR-0010](ADR-PLSQL-LOGGER-0010-enforce-retention-with-database-scheduler-jobs.md).
- **Parsing days.** A decimal value lost its fraction before rounding.
  Round positive preference values upward and reject malformed input
  independently of the session's decimal separator. Keep the TIMING level
  in both the constraint and documentation. Reject nonpositive settings
  before an operator can mistake them for an instruction to keep data.
- **Retention.** Converting the integer part of -0.5 erased its sign and
  ceiling then produced one day. Reject a minus before conversion for all
  retention and client expiry preferences. Preserve the previous value on
  failed writes. Stop an upgrade with the offending name before migration.
  Keep positive legacy spellings such as .5 and 7. A stored 1 carries no
  evidence of its origin, so leave it unchanged.
- **Level and purge safety.** See [ADR-0017](ADR-PLSQL-LOGGER-0017-validate-levels-before-purge.md).
  Keep the exact-name converter and its 3.1.1 sentinel. Reject invalid
  thresholds at the logging gate and before purge. Normalize level names
  at API boundaries. A typo previously made older ERROR rows eligible.
  Validate all applicable cutoffs before committing any deletes, including
  the days supplied directly by callers. Preserve the existing priority
  of category-specific durations and the PERMANENT exemption. Verify
  invalid inputs leave rows untouched and a later invalid category cannot
  cause a partial purge.
- **One deletion loop.** Resolve retention into a collection indexed by
  level. The same loop applies the minimum to each category, with separate
  commits to limit the scope of each transaction.

### Reading one committed purge policy

- **Failure.** The text overload read the minimum level in the caller's
  transaction. The numeric overload then read retention days autonomously.
  With DEBUG/7 committed and ERROR/90 pending, the resulting ERROR/7
  deleted a 60-day-old error that both policies would retain. Rolling back
  the caller could not restore it.
- **Decision.** Route both overloads through one private autonomous
  procedure. Fetch the Logger purge preferences in one query before
  planning the cutoffs. Separate reads inside the autonomous transaction
  could still straddle a concurrent commit. Keep explicit arguments,
  level-specific precedence, numeric NULL rejection and per-level commits
  as specified in [ADR-0017](ADR-PLSQL-LOGGER-0017-validate-levels-before-purge.md).
- **Verification.** The owner regression reproduces the lost error on
  the previous body. It now checks pending minimum, global and per-level
  changes, rollback to a caller savepoint and the effect of committing
  the new policy. An eligible DEBUG row proves that purge actually ran.

### Preserving schedules and operator intent

- **Jobs.** Recreating jobs on upgrade overwrote administrator
  choices. Keep schedules and disabled states. Create only missing jobs with
  sufficient privileges. Otherwise report the missing maintenance tasks so
  operators can schedule them externally. Verify fresh, restricted and
  customized installations. See [ADR-0010](ADR-PLSQL-LOGGER-0010-enforce-retention-with-database-scheduler-jobs.md).
- **Purge job.** Like 3.1.1, the installer creates a missing job enabled. An owner
  who removed it to keep the history must disable it instead. Creating it disabled
  based on log age would make the schedule depend on table contents.
  Disabling every missing job on reinstall would also leave maintenance
  inactive when an owner first receives CREATE JOB. To keep all history,
  [create the missing purge job disabled before upgrading](../upgrade.md#upgrade-steps).
- **First purge.** With an immediate start date on 19.33, a job created
  at 01:17:29 started about 109 ms later. A missing job recreated during
  an upgrade could therefore delete history before the operator could
  check retention. Locking the owner does not stop the job. Set the start
  date of each new purge job one day ahead and keep the daily 01:00 hour.
  The first eligible slot leaves at least 24 hours for review without a
  new preference. Leave existing jobs and hourly client expiry alone.
- **Job identity.** Preserve custom Scheduler definitions at installation.
  Report conflicting jobs in status. Before removal, verify block type,
  action and owner, allowing the whitespace used by 3.1.1. A suffix such as
  `logger.purge` alone could refer to a different schema.

## APEX and sensitive data

A useful snapshot must identify the right request without capturing
credentials. The main message must also survive a separate failure while
reading or storing item values.

[ADR-0020](ADR-PLSQL-LOGGER-0020-isolate-logging-failures.md) · [ADR-0022](ADR-PLSQL-LOGGER-0022-filter-sensitive-snapshots.md)

### From password filtering to explicit item selection

- **First exclusions.** The initial snapshot linked a message to its
  detail rows and excluded native password items. That rule missed
  credentials kept in ordinary text fields or application items. Automated
  checks also needed to distinguish a real APEX run from a database where
  the optional integration had compiled out.
- **Sensitive inputs.** See [ADR-0022](ADR-PLSQL-LOGGER-0022-filter-sensitive-snapshots.md).
  Replace the single APEX password exclusion with metadata checks and exact
  per-session exclusions. Test ordinary keys alongside password, hidden, file,
  encrypted, restricted and application items. Omit common CGI credentials and
  provide a parameter marker whose caller never passes the secret.
- **APEX selection items.** See [ADR-0022](ADR-PLSQL-LOGGER-0022-filter-sensitive-snapshots.md).
  The allowlist missed popup LOVs, single checkboxes, shuttles, select one, select many
  and comboboxes. They hold the same kind of value as select lists. The extended
  live test found none of the six on the previous build and all of them now.
- **No example for an APEX error handling function.** What such a function logs and shows
  belongs to the application. The guides describe the Logger calls it can use.

### Stable row identity and complete messages

- **APEX item identity.** Generate IDs on insert only. Updating
  the stored value used to consume a sequence number and replace the primary
  key. Check that the generated ID survives a value update.
- **Snapshot transaction.** Stop immediately after a failed main insert. Commit the formatted
  text and snapshot together. An item failure leaves the original message and
  main ID available for investigation. Exercise both failures with a real
  application item, plus a successful snapshot and an invalid item type.
- **Level consistency.** Without APEX, `log_apex_items` checked the requested
  level but always stored the diagnostic at APEX. Use the same stored level
  as the snapshot path. Test an explicit ERROR and the existing default
  (check DEBUG, store APEX) on installations compiled without APEX.
- **APEX messages.** `log_apex_items` formatted its message into a variable
  limited to 4,000 bytes. A longer message raised ORA-06502 after the main
  insert, so the snapshot was lost. Format into a PL/SQL string and apply
  the usual TEXT and EXTRA split to the result. Isolating the text update
  in its own exception block was rejected because [ADR-0020](ADR-PLSQL-LOGGER-0020-isolate-logging-failures.md) rolls back the
  text update and the item insert together.
- **APEX message text.** `log_apex_items` passed its text to `sprintf`, which changed
  texts such as `%sales%` that 3.1.1 stored as they were. Replace only `%s1`, which
  the default message needs. The extended APEX session check failed on the
  previous build and passed on the corrected one.

### Verification in a live APEX session

- **Session and item selection.** Use a disposable application with three
  application items and seven page items. Check the stored session ID,
  exact item names and complete values. A row count alone cannot distinguish
  an application item from a page item. Exercise ALL, APP, PAGE, page 1,
  an unused page and both settings for NULL values.
- **Sensitive data.** Confirm all eight synthetic markers exist in APEX
  session state before capture. Keep the metadata allowlist and explicit
  session exclusions. After reset, an explicitly excluded application
  item becomes eligible again. Replace its marker with a safe value before
  capturing it and verify restricted items remain excluded.
- **Failure isolation.** A rejected main insert leaves no current ID.
  A failed snapshot preserves the committed main row and its original
  message. Verify each failure increments the counter once, the caller
  can still roll back to its savepoint and the next call stores a fresh
  ID, formatted message and matching snapshot with a cleared error code.
- **Test cleanup.** Aborting both scripts after session creation left two
  APEX sessions even though the triggers and log level were restored.
  The client's rollback undid session deletion. Commit the deletion in
  the dedicated test connections. Repeat the injected failures and inspect
  the workspace from a separate connection. Both original errors surfaced,
  the previous WARNING level returned and no test triggers or sessions
  remained. Logger's transaction handling is unchanged.
- **Evidence.** SQLcl 26.2 on Autonomous Database Free 23.26.3.3.0 with
  APEX 26.1.5, English metadata and sessions created by APEX_SESSION.
  Both scripts passed after the abort probes. Independent queries found
  no synthetic secret markers in log text, extras or snapshot values.
  Other APEX versions and localized metadata remain unverified.
- **Long messages.** The APEX test failed before the message fix with
  `SNAPSHOT_FAILED` and ORA-06502 and passed on the corrected one in a real
  APEX 26.1.5 session. The 3.1.1 upgrade and fresh installation passed with
  SQLcl on Oracle Free and ADB Free, 138 checks without a failure. Native
  SQL*Plus, 19c and Enterprise Edition were not repeated.

## Performance and storage

Separate the cost of deciding whether to log from the cost of storing a
row. The measurements below describe the stated workloads and storage
settings. They do not predict latency on another installation.

[ADR-0002](ADR-PLSQL-LOGGER-0002-persist-logs-in-autonomous-transactions.md) · [ADR-0008](ADR-PLSQL-LOGGER-0008-cache-preferences-with-graceful-fallback.md) · [ADR-0020](ADR-PLSQL-LOGGER-0020-isolate-logging-failures.md)

### How the performance questions changed

- **From release rankings to workload measurements.** The comparison
  harness prefetched inputs and interleaved workloads in rotating version
  order to reduce warm-cache bias. Variation between runs still made
  rankings unreliable. Retire that harness, retain warmups and rotation
  within controlled experiments, and verify row counts independently of
  elapsed time. The [cache comparison](#why-the-global-application-context-was-retired)
  and [integrated cache measurements](#measuring-the-integrated-cache)
  cover the cost of a suppressed call.
- **Release evidence.** Keep correctness separate from throughput. Measure
  DEBUG decisions with a missing, active and expired client override, checking
  that an expired row falls back to the global level before deletion. Record
  measured times locally without a cross-version threshold. A database with
  APEX installed covers compilation and grants. Use a disposable application
  with synthetic session state to verify failure handling and item filtering.

### Stack capture and error plugin costs

**Method.** Measure the regular build after session encapsulation. It kept
session state private and used the values returned by the insert for the
error callback. Run SQL*Plus on Oracle Free 23.26.3.
Use a single disposable owner without scheduler jobs,
concurrent writers or client overrides. Commit preference changes before
warmup. In each session compile plugin support off, on, on and off in
that order. Alternate the order of the workloads. Each cell below is the
median elapsed time in microseconds per call across six batches of 1,000
calls, each preceded by 100 warmup calls. Check stored levels, stacks,
payload lengths, error codes, callback counts and failure diagnostics
outside the timer. See the [reproduction steps](../../tests/README.md#stack-and-error-plugin-costs).

**Interpretation.** With support compiled in and PLUGIN_FN_ERROR set to
NONE, ordinary writes still return the stored fields. The difference on
DEBUG and INFO estimates the cost of the compiled path including RETURNING.
ERROR also publishes the record and reads the plugin preference. The
callback column adds dynamic dispatch and a session counter. Every ERROR
call handles a raised exception and records its stack.

| Workload | Stack | Plugin off | Compiled, NONE | Counting callback |
| --- | --- | ---: | ---: | ---: |
| DEBUG | Off | 136.5 | 156.4 | — |
| DEBUG | On | 207.1 | 225.7 | — |
| ERROR | On | 235.9 | 274.0 | 338.4 |
| INFO, NULL EXTRA | Off | 129.8 | 149.3 | — |
| INFO, NULL EXTRA | On | 191.0 | 218.4 | — |
| INFO, 1,024 characters | Off | 161.0 | 180.5 | — |
| INFO, 1,024 characters | On | 231.2 | 250.0 | — |
| INFO, 2,048 characters | Off | 3703.6 | 3693.0 | — |
| INFO, 2,048 characters | On | 3781.2 | 3696.6 | — |

The first run used 2,048 ASCII characters for INFO. Two fresh sessions
in the same schema repeated the entire probe with NULL and 1,024 characters.
The table reports DEBUG and ERROR from the first run. Across all three
runs, stack capture added 63–71 µs to DEBUG with plugins off. Compiling in
plugin support added 14–22 µs to plain DEBUG without a stack. Dispatching
the counting callback added 64–78 µs over the compiled ERROR path with
NONE. These are differences of medians on one host. The short call chain
and minimal callback exclude deep application stacks and real plugin I/O.

**Decision.** Keep plugin support conditional and retain one shared
insert. The extra cost on ordinary writes is measurable. Splitting the
statement would duplicate column mapping and require both paths to stay
consistent as the schema evolves. Keep the existing stack default for
diagnostic value. Owners can disable capture for ordinary writes.

**Separate observation.** The large INFO increase at 2,048 characters
also occurs with both features disabled. The test PDB used AL32UTF8 and
a SecureFile CLOB with in-row storage enabled and caching disabled.
The larger payload timings overlap across plugin modes. This probe cannot
identify a storage threshold or attribute the increase to a specific I/O
operation. Investigate payload size and storage independently before
changing the insert or extrapolating these timings to other systems.

### Where EXTRA begins to use out-of-row storage

**Question.** The stack and plugin comparison found a sharp increase in INFO latency between
1,024 and 2,048 ASCII characters. Compare Logger with a direct autonomous
insert into the same LOGGER_LOGS table. Both use the same sequence, one
commit per row and a prebuilt CLOB. Disable stack capture and plugins.
Keep LOGGING enabled throughout.

**Setup.** Build with SQLcl using the same Logger implementation as in
the stack and plugin comparison. Only documentation and benchmark scripts changed between the
two builds. Run SQL*Plus on Oracle Free 23.26.3 in a local Podman container.
The database reported AL32UTF8, ARCHIVELOG
and FORCE LOGGING. EXTRA used SecureFile with in-row storage enabled,
8 KiB tablespace blocks, no compression and no deduplication. A pilot
on a separate table found the first direct LOB write at 1,985 characters.
A first rehearsal on LOGGER_LOGS lost later output to a package reset.
Exclude it and re-enable DBMS_OUTPUT after each reset.

Two complete sessions ran the [LOB probe](../../tests/README.md#securefile-extra-writes)
in the same schema. The 384 batches checked 21,120 committed rows including
warmups. Each cell below is the median of eight batch averages, each with
50 timed writes after five warmups. Times are microseconds per row.
Insert includes sequence allocation. Only the direct control times the
COMMIT statement separately. Totals also include PL/SQL overhead.

| ASCII chars | Cache | INFO total | Direct total | Insert | Commit | INFO redo bytes | INFO foreground write bytes | LOB blocks used per row |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1,984 | NO | 221 | 200 | 154 | 33 | 5,564 | 0 | 0 |
| 1,984 | YES | 206 | 186 | 143 | 31 | 5,611 | 0 | 0 |
| 1,985 | NO | 3,763 | 3,687 | 3,597 | 66 | 6,094 | 8,192 | 1 |
| 1,985 | YES | 256 | 234 | 187 | 35 | 5,988 | 0 | 1 |
| 2,048 | NO | 3,839 | 3,893 | 3,810 | 68 | 6,229 | 8,192 | 1 |
| 2,048 | YES | 261 | 244 | 196 | 37 | 6,095 | 0 | 1 |
| 4,096 | NO | 3,720 | 3,702 | 3,613 | 66 | 10,732 | 16,384 | 2 |
| 4,096 | YES | 283 | 259 | 211 | 36 | 10,373 | 0 | 2 |

**Finding.** At 1,985 characters, DBMS_SPACE showed one additional used
LOB block per row in both modes. With NOCACHE the writing session also
reported one direct LOB block write per row. The jump occurs inside the
insert even when bypassing Logger. At 2,048 characters CACHE reduced INFO
latency by a factor of 14.7 on this host. Logical reads stayed near 11
per row, median physical reads were zero and both modes generated about
6 KiB of redo. The session recorded no redo sync writes inside the timed
loops. The COMMIT timings cannot predict a client durability round trip.
Session counters exclude background writeback and other sessions.

**Initial decision.** Defer changes to the package and installation defaults
until the [two-database comparison](#choosing-cache-logging-for-new-tables).
Keep existing DBA storage choices on upgrade. Sites with frequent large
EXTRA values should benchmark CACHE with LOGGING under representative
concurrency and check buffer cache pressure and background writes before
adopting it. The measured boundary depends on storage and character
representation. Hard-coding a character limit or truncating payloads
would risk losing diagnostic data.

### Choosing CACHE LOGGING for new tables

- **Question.** The Free probe left the defaults unchanged pending a 19c comparison.
  An external analysis then confirmed the storage boundary and the direct
  writes on 19c and 26ai, independently of Logger. Check the cost of caching
  before changing the default.
- **Setup.** Enterprise Edition 19.33 and 23.26.4, one host, ARCHIVELOG and
  FORCE LOGGING, AL32UTF8, 8 KiB blocks. Four-second bursts of INFO calls with
  stack capture, two rounds per mode in the order NOCACHE, CACHE, CACHE,
  NOCACHE. Values are mean milliseconds per call.

| ASCII chars | Sessions | 19.33 NOCACHE | 19.33 CACHE | 23.26.4 NOCACHE | 23.26.4 CACHE |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 1 | 0.32 | 0.29 | 0.24 | 0.25 |
| 500 | 8 | 0.35 | 0.35 | 0.34 | 0.33 |
| 4,096 | 1 | 4.01 | 0.41 | 4.25 | 0.41 |
| 4,096 | 8 | 4.62 | 0.68 | 5.07 | 0.71 |
| 32,000 | 1 | 4.25 | 0.53 | 4.48 | 0.61 |
| 32,000 | 8 | 5.93 | 3.96 | 6.41 | 5.06 |

- **Client calls.** One call of 4,096 characters per round trip, each waiting
  for its commit. The median of six runs fell from 5.2 to 2.9 ms on 19.33 and
  from 5.1 to 3.2 ms on 23.26.4.
- **Cost.** Redo per row was nearly equal at 4,096 characters. At 32,000
  characters and eight sessions the slowest CACHE calls took up to 1.9 s, against
  0.3 s with NOCACHE. Log file switches also occurred in these runs.
  With log data of about 2.5 times a 976 MB cache on 19.33, 0 and 8 percent
  of a frequently read table had to be read again. On 23.26.4 with about
  1.4 times a 2,240 MB cache it was 0 and 18 percent, and 0 with NOCACHE.
- **APEX items.** `ITEM_VALUE` showed the same boundary. A direct insert of
  1,985 characters fell from 2.6 to 0.17 ms and from 3.3 to 0.11 ms.
- **Decision.** Create both columns with CACHE LOGGING in new installations.
  Never change existing tables. Document the check, the change and the way
  back. No character limit enters the code.
- **Limits.** Short bursts on one host do not replace a sustained test.
- **Evidence.** Oracle Free and ADB Free passed 146 checks with SQLcl. 19.33 and
  23.26.4 each passed 45 upgrade and 34 fresh-install steps with SQL*Plus,
  14 performance checks and the remaining client verification checks. A fresh
  installation reported CACHE and an upgrade kept NOCACHE on all four.

### Limits of failure isolation under memory pressure

- **ORA-04031.** An undersized test instance showed that on 23.26.4 this
  error passes every PL/SQL handler, including one that does nothing. A plain
  insert and 3.1.1 behaved the same. On 19.33 the handlers ran. Regard this
  as an Oracle bug. Oracle has not confirmed it yet.
- **No workaround.** Writing from another session needs shared pool for the
  handover, delays entries and loses the immediate log ID and status. Checking
  free memory first costs every call and extra grants, and can still lose the
  race. Avoiding the CLOB would not help because a parse call failed the same
  way. These options were assessed, not tested. Prevention belongs to shared
  pool sizing and bind variables, handling to the client.

## Building and testing Logger

The build must be usable from a checkout and a connection string.
A managed database, an existing Oracle installation and a disposable
container exercise the same core scripts. Each runner must report what
actually ran and preserve the first failure.

[ADR-0011](ADR-PLSQL-LOGGER-0011-keep-build-and-test-cores-provider-independent.md) · [ADR-0015](ADR-PLSQL-LOGGER-0015-preserve-test-settings-and-report-failures.md)

### Independent builds and reproducible fixtures

- **Distribution.** Early snapshots included release material. Keeping generated archives in
  source control made it possible to ship stale output. Move to generated
  artifacts and a year, release and patch number. Validate the version,
  tools and arguments before assembling a release. These packaging iterations
  introduce no additional supported upgrade baseline.
- **Development environment.** Generate no-op bodies and test artifacts outside tracked source. Supply
  editor settings compatible with the Oracle extension while keeping the
  command-line build independent of that editor.
- **Build usability.** Offer isolated container builds, test packaging and allow help without
  zip installed. Remove untested demos from the product to avoid distributing
  examples that diverge from supported APIs.
- **Self-contained build and tests.** Accept connection strings
  to empty schemas. Optional wrappers start official Oracle images directly.
  Replace historical downloads with the pinned local 3.1.1 reference.
  Validate build receipts and output ownership before reuse or replacement.
  Give performance users a separate namespace and restrict cleanup to
  provisioned accounts. Measure current workload timings and expected row
  counts. Run-to-run variance made release rankings unreliable. See [ADR-0011](ADR-PLSQL-LOGGER-0011-keep-build-and-test-cores-provider-independent.md).
- **Patch upgrades.** Keep the local 3.1.1 fixture for upstream compatibility.
  For published fork versions, test each selected release ZIP directly
  against the same target. A successful intermediate upgrade could otherwise
  hide a missing migration. Check settings, an original log row, an active
  plugin and consumer grants before uninstalling each test installation.
- **Build schema independence.** Comparing two Oracle builds revealed that
  DBMS_PREPROCESSOR expanded `$$plsql_unit_owner` to the build account in
  the no-op body. Omit the two unused private stack helpers from this
  variant and reject a generated body that still contains the lookup.
  The regular package resolves its owner when compiled at the installation site.
- **Shared artifact.** Include the changelog, contributor guide and test
  guide in the input digest. They ship in the ZIP and a documentation-only
  edit must invalidate a cached build. Compare extracted files across build
  accounts, since ZIP timestamps can differ.

### Database provisioning and cleanup

- **Database providers.** The first container workflow delegated the database
  lifecycle to a companion project. ADB Free added APEX coverage. Container
  readiness can precede SQL connectivity, so retry SQL and use the
  instance's own wallet over TCPS. The self-contained wrappers kept both
  checks when they took over the lifecycle of the official images.
- **Provider responsibilities.** Separate copies of release tests had
  different artifact selection and failure handling. Keep database setup,
  connections, transport and server prerequisites in the provider. Run
  the same repository tests for upgrades, installation guards, scheduled
  jobs, Data Pump and moving a caller to a no-op owner. Keep experiments
  that change instance settings outside portable test runs.
- **Concurrent runs.** Use a private results directory per run. Isolate
  disposable instances and verify resource ownership during cleanup.
  Serialize launches that reserve the same fixed ports. A run interrupted
  before the results directory exists inside the container must still
  release its resources and report the interruption.
- **Optional image handoff.** Allow prepared images for specialized tests. Validate the handoff so an
  incompatible image cannot silently turn an intended APEX run into a
  partial test. Standard runs must remain independent of image factories.
- **Test databases.** The helper used to remove secret names for both
  providers, even with no container. Check the provider and all ownership
  labels before removal. Clean up only successful creates by ID after a
  failed start. The image runner now tracks each resource separately and
  checks a per-run volume label. Unlabelled leftovers need manual review.
- **Logins.** Build and test scripts passed connection strings as client
  arguments, visible in the process list. They now send each login on
  standard input and hand connections to each other by environment. The
  options remain. `LOGGER_CONNECT` and `LOGGER_ADMIN_CONNECT` replace them
  where other users share the machine.
- **Test prefix.** Provisioning dropped existing users and tablespaces under
  the chosen prefix. It now refuses them. After a failure it drops only what
  the same run created, even when two runs race for one prefix.
- **Tablespaces.** `--keep-existing` reused tablespaces that cleanup later
  dropped. No script used the option. Remove it and refuse existing tablespaces.
- **Partial environments.** A failure in build-only provisioning or while the
  performance runner created a consumer could leave accounts behind. Both now
  drop every account they created, and no other.
- **Connections without a password.** Moving the login to standard input had
  a side effect. SQL*Plus rejected `user@service` as a syntax error, continued
  without a session and exited successfully. The scripts now refuse it.

### Test isolation and parallel execution

- **From an installed test package to external checks.** Removing the
  legacy test package kept test dependencies out of an application
  installation. The SQL suites checked integer handling, normalization
  and preference triggers. Optional utPLSQL suites covered regular, debug
  and no-op builds. The project later consolidated these checks into SQL.
- **Reproducible scenarios.** Keep timestamped logs, parameterize user creation and
  exercise consumers, APEX and owners without context privileges. These
  scenarios uncover permissions errors invisible to owner-only tests.
- **Parallel execution.** Split scenario, APEX,
  shell and SQL helpers so isolated runs can share checks. Record build
  and regression guarantees in the specification. Cache inputs and measure
  performance separately from correctness. Parallelism requires separate
  schemas, logs and stable shared artifacts.
- **Shared helpers.** Extract common assertions, workload warmup and
  scenario coordination. Require evidence that APEX actually ran, make
  FGA probes repeatable and avoid rerunning the same migration in multiple
  scenarios. An owner lacking optional privileges can only exercise
  installations that those privileges permit.
- **Test boundaries.** Keep legacy fractional migration separate from
  strict new settings. Seed obsolete DML grants only for the upgrade
  consumer and exercise both writers before granting read access. Check
  generated validation blocks for SQL client delimiters. Restore changed
  global preferences and clean up test triggers and APEX sessions on
  failure while preserving the original exception. Track objects created
  by the test so an existing trigger cannot be replaced or dropped.
- **Former utPLSQL suites.** The logic package referenced LOGGER_LOGS_SEQ
  directly. Removing the test packages between no-op checks and regular
  installation preserved the sequence dependency guard. Cleanup failures
  had to remain visible.
- **Duplicate tests.** The optional utPLSQL suites repeated the SQL test scripts.
  Move their three unique checks and remove them. The fresh installation no longer
  creates a second consumer with the same grants. The upgrade keeps its old user.

### Detecting failures in scripts and generated SQL

- **Runner failures and compiler state.** A successful second
  SQL client could hide setup failure. Partial recompilation could silently
  disable features. Preserve complete settings and report failures through
  the scenario counters. [ADR-0015](ADR-PLSQL-LOGGER-0015-preserve-test-settings-and-report-failures.md)
  records alternatives, cleanup and database verification.
- **Legacy trigger diagnostics.** The 3.1.1 installer creates BIU_LOGGER_PREFS
  before adding PREF_TYPE. SQLcl prints PLS-00049 for NEW.PREF_TYPE while
  SQL*Plus initially reports only a compilation warning. Use SHOW ERRORS
  on that trigger in the test copy so both clients record the same error.
  Accept it only during that definition. The legacy installer recompiles
  the trigger itself. Require valid objects and an enabled trigger before
  starting the upgrade so the new installer cannot hide a broken baseline.
  The fork creates the columns and package before the trigger.
- **Build diagnostics.** A SQL client can print errors and return success.
  An asynchronous log writer could hide the last diagnostic from the scan.
  Use a unique file per invocation, wait for the writer and reject scan
  failures before packaging. Exercise buffered output with the SQL mock.
  Recognize both SQLcl and SQL*Plus diagnostics in the real build test.
- **Double failures.** On Oracle Free a second `raise_application_error`
  during cleanup could clear the pending exception. A bare re-raise then
  produced ORA-21002. Capture the original stack and backtrace before
  cleanup. Re-raise unchanged if cleanup succeeds. If both fail, preserve
  the test assertion code and report both causes. Native Oracle codes
  cannot be used as application error numbers, so report them in the text
  of the test-only ORA-20189 diagnostic. Share this handler across the
  affected test scripts. No public Logger API or runtime behavior changes.
- **Client and runtime differences.** SQL*Plus wrapped timing records
  before the elapsed value. Set LINESIZE explicitly to keep each record
  parseable. Match wrapped installation diagnostics across line breaks
  while still checking the exit code. A capped backtrace left the diagnostic below
  4,000 bytes in short schema names. Use a longer recursive procedure
  name so the truncation assertion exercises an oversized diagnostic.
- **Cross-client ZIP review.** SQL*Plus inserted record separators after
  multiline uninstall rows. SQLcl added a blank before the final no-op
  slash. Disable record separators and normalize only the package ending,
  preserving blank lines inside the body. Compare file contents independently
  of archive metadata.
- **Runner failures.** A failed privilege check invalidates the entire
  restricted-install scenario. Count it once and skip installation while
  still writing the summary. Report unexpected utPLSQL debug cleanup
  failures. Abort the regression script on a failed level probe because
  later checks depend on its trigger and level state. Preserve the first
  exception if cleanup also fails. Only the original 3.1.1 fixture needs
  the context grant, so document and exercise it in A alone.
- **Coverage limits.** Compare total row counts in the idle suppression
  benchmark to catch timer writes with a null scope. A deliberately added
  unscoped row failed the probe. Retain the zero-lifetime equality check
  as an invariant. It cannot reliably reproduce an old clock-boundary
  race. The release link check covers the Markdown forms used here.
- **Client compatibility.** The regression run exposed ORA-17104 in
  SQLcl at the level visibility cleanup include. SQL*Plus also failed to resolve a
  relative path crossing a subdirectory. Invoke the committed-level test
  at the top level and keep its nested cleanup include in the same folder.
  Both clients then ran the level and plugin checks on Oracle Free 23.26.3.
- **Runner failures.** Check the client banner before starting or replacing
  a build container. A missing SQL script can produce SP2-0310 with a
  successful client exit. Quote paths and individual arguments, enable
  OS error handling and propagate both the client status and missing-file
  diagnostics. SQL*Plus split the inherited path of a nested `@@` at a
  space. Using relative paths instead produced ORA-17104 in SQLcl inside
  a PL/SQL block. Use a private temporary directory link for paths with
  whitespace and remove it when the invocation exits.
- **Regression teardown.** A missing PLUGIN_FN_ERROR indicates a damaged
  installation. Remove the remaining test objects before reporting the
  missing preference. Only the test that deliberately deletes the row
  restores NONE. Preserve the existing failure status on a client error.

- **Static analysis.** Check the PL/SQL sources with ZPA before the database
  tests. It parses the complete packages and evaluates conditional compilation.
  Enable only rules for technical errors. Style rules would cause changes
  without a benefit. Leave out transaction control and dynamic SQL for now
  because they report intended code. Declare variables that only APEX code
  uses in the same conditional branch, so unused variables are reported in
  every configuration. Download a pinned version with a checksum instead of
  adding a build dependency. ZPA accepts unknown rule names and empty input,
  so each run also checks a file with one error per rule and the number of
  files.

### Regression tests on existing databases

- **Session settings.** Running the same four tests with both decimal
  separators checks the behavior callers see. Reuse their assertions,
  including the autonomous LEVEL update blocked by its caller. Insert a
  legacy APEX override directly because SET_LEVEL maps new requests to
  DEBUG. Fail on invalid objects. Keep database-wide cache changes and
  resource exhaustion experiments outside these tests.
- **Client failures.** A missing nested file and a failed login can
  prevent the intended SQL from running. Exercise both script helpers
  with real clients. Check that the input following a refused connection
  does not run. Use a closed local port to avoid locking a real account.
- **Changing owners.** Replacing a package in place does not test a
  stored consumer's dependency on a private synonym. Establish a real
  write, redirect the caller to a second, no-op owner and remove the old
  installation. Require a valid caller and an empty log after the move.
- **Installation guards.** One customization can hide the effect of
  another. Exercise the job action, NOVALIDATE and a foreign key renamed
  in place separately as well as in combination. Check that uninstall
  preserves an application trigger with a LOGGER prefix on another table.
  Its reference to the removed package can become invalid.

### Testing the distribution on GitHub

- **One build per run.** The offline contracts simulate SQL clients, so
  they cannot establish that the generated installers compile. Run the
  existing upgrade and fresh installation scenarios on Oracle Free and
  compare their expanded build with the ZIP. Keep the runners independent
  of GitHub so contributors can repeat the checks locally. Automatic runs
  are public only. Allow manual runs in private repositories so maintainers
  can check the hosted runner before going public and control minute usage.
- **Release text.** Finalize the README and changelog before the matrix.
  Use the version as the changelog heading and let GitHub record the
  publication date. Editing the files after testing would change the ZIP.
  Check the heading and preparation notice on tags.
- **Release drafts.** An older build of the same version passed the
  local upload checks with its own valid checksum. Build the installer
  from the public tag instead. Compare the extracted ZIP with the files
  tested on Oracle Free. Pass that ZIP and its SHA-256 file to a separate
  job with release write access. Verify the checksum again and stop if
  the tag already has a draft or release. Keep publication manual.
- **Release policy.** Publish stable releases directly after the full test
  matrix passes and an independent review confirms release readiness.
  Ship subsequent fixes as patch releases. Without an established group
  of external testers, a separate release candidate process would add
  work to version and distribute builds with little extra test coverage.
- **Independent builds.** ZIP timestamps can change the digest across
  runners. Compare extracted paths and bytes with the local reference
  build from the final matrix. Run upgrade compatibility and Data Pump
  on both Enterprise Edition versions using the exact draft ZIP. A service
  manager can drop an exported path and a cached build can take precedence.
  Pass the path explicitly, reject missing input and check the container's
  SHA-256 against the downloaded checksum before testing.
- **Artifact selection.** A combined run could install a local build in
  some schemas and the downloaded release in others. Choose once before
  provisioning. For a supplied ZIP, verify its checksum and version,
  extract once and check the archive and file tree again in each worker.
  A checksum identifies the input. The separate comparison against the
  reference build still establishes that the contents match. Keep the
  empty-schema guard even when skipping the build. Run the minimal-privilege
  build separately so it cannot replace the installer under test.
- **Suite results.** A successful final command could hide an earlier
  failure. Wait for every worker and check its exit status alongside its
  counts. Reject incomplete results, keep independent suites running and
  report cleanup failures even after successful tests. A real failure
  in the locked-owner test on 19.33 left the matrix, regression and
  performance suites green. The combined run correctly returned failure.
- **Runner cross-check.** Compare case names and outcomes across runners.
  Totals alone could hide a dropped test. All four databases reproduced
  the previous 48 upgrade and 30 fresh-install cases each. The ordinary
  owners skipped the fine-grained auditing probe in both paths. Run it
  with an explicit DBMS_FGA grant in a separate schema on each Enterprise
  Edition database. Both passed all 132 regression checks there.
- **Release tests on existing databases.** Require an explicit selection
  and distinct empty schemas before installing. Use the existing upgrade,
  guard and optional-job tests with the same verified ZIP. Keep operations
  that lock an account or create server-side files out of the default run.
  A failed suite must not mask the result of another.
- **Locked-owner purge.** The original schedule allowed a successful
  run during installation. With the new delay, require zero prior runs
  and check the first scheduled time before accelerating the job in a
  disposable schema. Disable it and seed an expired row with a unique
  marker. Verify the marker through the admin connection before locking
  the owner. Enabling the job can reset the run count. Require a completed
  run, a locked account and removal of the marker after enabling the job.
  Release the lock on normal completion and on a database exception.
- **Schema remap.** Export from the source owner and import into a second
  owner using a dedicated database directory. Both owners completed the
  remap on Free 23.26.3 without full database export or import roles.
  Check data and CLOB content,
  effective client preferences, dependencies, constraints, job state,
  sequence advancement, trigger rejection and purge before reinstalling.
  Otherwise installation could repair a broken import and hide the loss.

### Testing visibility across connections

- **Interrupted uninstall.** When the compatibility runner kept the input
  pipe open to hold a table lock, SQLcl waited for end of input before
  executing the lock statement. Send login and lock together over a
  separate startup pipe. Closing that pipe lets both clients execute
  the statement while the session stays open until the uninstall probe
  finishes. The temporary script name points to a file descriptor so
  the connection string stays out of files and command arguments.
- **Session coordination.** A SQL*Plus client producing output could keep
  restarting a per-line timeout. If a reader stopped after an error, the
  client could then block on a full FIFO while the parent waited for it.
  Use one deadline per acknowledgement, distinguish EOF from timeout,
  close both directions and give each owned client a bounded grace period
  before escalating from TERM to KILL. Report success only after reaping
  both clients. Bound the separate recovery connection too. Enable the
  trigger before using SET_LEVEL to restore DEBUG after a committed delete.
- **Plugin lifetime.** Registration changes the preference before
  LOGGER_CONFIGURE issues DDL. Exit with rollback on SQL and OS errors.
  A rollback cannot undo a registration already committed by DDL. Run
  repeatable teardown before raising an assertion failure and retry it
  from a fresh connection on runner failure. Clear only the test callback,
  drop the fixtures and keep the original client exit status. Report a
  failed recovery separately. Keep plugin support compiled in to avoid
  another recompilation after callback failures. NONE disables dispatch.
- **Verification.** Exercise EOF, blocked output, noisy and unresponsive
  clients with a shell substitute. On Oracle Free 23.26.3, interrupt the
  visibility test after the committed deletion and run it again. Inject
  failures before configuration, during callback verification and at the
  assertion summary. Check the original error and inspect the schema
  from another session. Normal SQL*Plus and SQLcl runs each passed 94
  checks and skipped the FGA probe because the owner lacked DBMS_FGA.

### Examples that run with the stated privileges

- **Example testing.** Extract role-labelled SQL directly from Markdown to
  avoid maintaining duplicate examples. Separate scripts from output and
  signatures. Keep destructive administration examples out of the generated
  consumer scripts. Test plugin creation, registration, recursion and removal
  separately in a disposable owner. Use a SQL literal for the APEX level
  and join on the actual log ID, including messages with no eligible items.
- **Configuration.** Document both client removal overloads together and
  distinguish rounded preferences from whole-day purge arguments. Explicitly
  distinguish a valid decimal comma from zero and unreadable legacy values.
- **Publication of examples.** A malformed late Markdown block could leave
  an executable prefix on stdout. Stage the complete script before emitting
  it. With `--output`, rename a temporary file beside the destination so
  failed extraction preserves the previous file. Keep stdout for callers
  that consume a stream. Extract destructive owner examples only on explicit
  selection and run them last in a disposable installation.
- **Evidence.** Verify both allowed payments and both suppressed scopes
  through a separate reader. Check each plugin invocation separately so
  duplicate recursion cannot hide a missing callback. Exercise malformed
  blocks and misleading output without a database.

## Release evidence

The [final compatibility matrix](#upgrade-and-application-compatibility-evidence)
covers the source tree tagged `v27.1.0`. Earlier runs used development builds.
Their counts vary as scenarios were added or consolidated. For supported
versions and test scope, see [database compatibility](../requirements.md#database-compatibility).

[ADR-0005](ADR-PLSQL-LOGGER-0005-use-rerunnable-state-aware-installation.md) · [ADR-0011](ADR-PLSQL-LOGGER-0011-keep-build-and-test-cores-provider-independent.md) · [ADR-0015](ADR-PLSQL-LOGGER-0015-preserve-test-settings-and-report-failures.md)

### Independent checks on both database lines

- **Evidence.** A patched Oracle home identifies the binaries. The PDB
  running Logger must also have the SQL patches. Check OPatch against
  VERSION_FULL and DBA_REGISTRY_SQLPATCH in each fresh Enterprise Edition
  environment. Record COMPATIBLE separately because it controls which
  features an application can use. Both PDBs use AL32UTF8 and STANDARD
  string sizes.
- **Test boundaries.** Use the SQL*Plus executable from each home and
  utPLSQL 3.2.3. Keep the 3.1.1 upgrade and restricted fresh installation
  in separate schemas. Grant DBMS_FGA directly to a third owner to exercise
  CURRENT_SQL in a real audit handler without broadening the installation
  grants. Repeat status, pending preference changes, session and debug
  checks with both decimal separators.
- **Compatibility.** Keep the same package on both lines. The 19.33
  upgrade exercised the 3.1.1 caller and all five expected PLW-06020
  warnings, including the deprecated collection variable. A fresh install
  compiled the specification before the preference trigger existed. The
  trigger could call its restricted helper and consumers could not.
  Omitted collection arguments and recursive callbacks with a non-null
  CLOB in the bound record worked on 19c. No conditional implementation
  or higher minimum RU is justified by these checks.
- **Results.** SQL*Plus on 19.33 (RU 39915792, COMPATIBLE 19.0.0) and
  23.26.4 (RU 40007731, COMPATIBLE 23.6.0) passed 43 upgrade and 32
  fresh-install groups each. SQLcl 26.3.1 repeated both lanes on 23.26.4.
  As expected, the normal owners skipped the FGA probe. Both dedicated
  owners passed all 96 regression checks, the three interrupted plugin
  tests and 30 debug checks per decimal separator. Nested SQL*Plus cleanup
  preserved the original failure even when cleanup itself raised an error.
- **Runtime decisions.** Keep the result cache. In each PDB two sessions
  agreed on visibility after commit and rollback with the cache enabled
  and bypassed. Missing, active and expired client overrides each passed
  10,000 decisions per mode. A suppressed log took 2.77 µs with caching
  and 13.54 µs with bypass on 19.33, and 3.52 µs and 15.49 µs respectively
  on 23.26.4 (100,000 calls per measurement). Restore caching after the
  probe. Both four-session runs passed 14 checks and wrote the expected
  20,560 rows each.
- **Stack and callback costs.** Retain optional stack capture and the
  shared insert path. In 66 samples per PDB with a 1,024-character INFO
  payload, enabling the DEBUG stack without plugin support added about
  61 µs on 19.33 and 62 µs on 23.26.4. Dispatching an ERROR callback
  added about 69 µs and 73 µs over compiled support with NONE. These
  differences of local medians are observations, not release thresholds.
  See the separate results for [LOB storage](#choosing-cache-logging-for-new-tables)
  and [live APEX capture](#verification-in-a-live-apex-session).

### A shared archive for Free and Autonomous Database

- **Reliable test runs.** Reject `--no-apex` combined with `--adb` or
  `--apex-only` in either order. Previously the last switch could leave
  both providers disabled and report success without testing anything.
  Pad short generated test passwords to meet the ADB minimum after
  removing underscores. Accept tabs as well as spaces in SQL*Plus job
  status output while still checking each named job and its exact state.
- **Matrix.** Oracle Database Free 23.26.3.0.0 passed 43 upgrade and 32
  fresh-install steps with SQL*Plus including utPLSQL 3.2.3. SQLcl 26.2
  on Free and both clients on Autonomous Database Free 23.26.3.3.0 passed
  40 upgrade and 29 fresh-install steps each. Keep FGA privileges out of
  these owners. A separate Free schema with DBMS_FGA passed all 96
  regression checks. Optional scheduler jobs and live APEX 26.1.5
  snapshot, exclusion and failure checks also passed. The Free performance
  suite passed 14 checks with four consumers and 1,000 iterations each.
- **Packaging.** Compare extracted files because ZIP metadata can vary.
  All 57 files matched across the two SQL*Plus builds and the shared
  SQLcl build. The 19.33 and 23.26.4 Enterprise Edition runs
  [on both database lines](#independent-checks-on-both-database-lines) predate
  this build.

### Verifying the SQL client and deployment variants

- **Switch verification.** `test_noop_switch.sql` failed after the long APEX message fix
  and passed after the no-op compiler flag fix. Oracle Free and ADB Free passed 142 checks with SQLcl.
  A 23.26.4 Enterprise Edition PDB passed 44 upgrade and 33 fresh-install
  steps with utPLSQL 3.2.3 and 14 performance checks. These used SQLcl
  26.3.1, as the client check below established. With SQL*Plus it passed all 99 regression checks
  with DBMS_FGA, session, status and failure checks with both NLS decimal
  separators, and level visibility with and without the result cache.
  The APEX tests passed on ADB Free.
- **Client selection.** The test runners preferred SQLcl even when
  `SQL_CLI=sqlplus` was set, unlike `build.sh`. The no-op switch matrix on 23.26.4
  had therefore not used SQL*Plus. The runners now honor the setting and
  reject a client that does not work. SQLcl was disabled in the containers
  for the repeated runs.
- **Repeat with SQL*Plus.** Enterprise Edition 19.33 and 23.26.4 each passed 44 upgrade
  and 33 fresh-install steps with SQL*Plus and utPLSQL 3.2.3, all 99
  regression checks with DBMS_FGA and 14 performance checks. The remaining
  no-op switch checks passed on both. The product code was unchanged
  across the client comparison. The databases were restored from cold backups with successful
  SQL patch registration.
- **After login and account cleanup changes.** Oracle Free and ADB Free
  passed 142 checks with SQLcl. The full SQL*Plus matrix passed again
  on 19.33 and 23.26.4.
  The APEX session checks were not repeated because the package and its APEX
  code had not changed since the no-op switch fix.

### Reviewing the installation and test harness

The review covered changes since the APEX snapshot and level reporting
fixes through the CLOB cache change. These included switching to the no-op package,
preserving existing constraints, selecting the SQL client, protecting
logins and test accounts, and caching large CLOBs on fresh installations.

Six reviews found no defect in the product code. The findings concerned test
scripts and documentation. Open assumptions were checked with SQL*Plus 19.33
and 23.26.4 and with SQLcl.

- **Refuted.** Failed logins and missing scripts end both clients with an error.
  The uninstall script never dropped triggers by name, because the build
  generates it from a schema that contains only Logger's own objects.
- **Tests.** The suite now covers ORA-00060 for a level change that waits for
  its own caller, and the logging attribute of both CLOB columns.
- **Evidence.** Oracle Free and ADB Free passed 146 checks with SQLcl. 19.33 and
  23.26.4 each passed 45 upgrade and 34 fresh-install steps, 14 performance
  checks and the additional regression, visibility and NLS checks with SQL*Plus.

### Upgrade and application compatibility evidence

The final compatibility matrix for 27.1.0 passed all 312 steps across four
environments. Each passed 78 steps, with 48 for the upgrade from 3.1.1 and
30 for a fresh installation with restricted privileges. The two Enterprise
Edition runs used SQL*Plus on 19.33 and 23.26.4. Oracle Free and ADB Free
each ran with SQLcl.

Separate checks covered the 3.1.1 comparison, installer safeguards and
Data Pump on both Enterprise Edition versions. The
[live APEX checks](#verification-in-a-live-apex-session) passed on ADB Free.
The test script creates its own application. Snapshots also work when the
Logger owner belongs to no workspace.

For 27.1.1 the matrix passed all 468 steps in six environments. Standard
Edition 2 on 19.33 and 23.26.4 joined the previous four. The
[requirements](../requirements.md#database-compatibility) list versions and scope.

## Documentation and maintenance

The public guides describe the behavior an operator or developer can
rely on. The decision records explain the current design. This history
also preserves earlier choices that explain a migration or a trade-off.

[ADR-0001](ADR-PLSQL-LOGGER-0001-record-architecture-with-arc42-and-madr.md)

### Making the guides usable outside a checkout

- **Upgrade guidance.** Explain observable symptoms for existing
  OraOpenSource installations. Keep the supported direct path in the
  installer guide. Label the earlier fork notes as development history.
  Correct the old description of error text. The original handler appended
  the error stack to supplied text. The fork separates message, stack and
  code. The optional UTC script leaves the final transaction to its operator.
- **Artifact.** Include the changelog, contributor notes and test guide so
  local links resolve without a checkout. Generate VERSION from the build
  argument to match the package even on an override. Keep fixtures and
  executable test code out of the archive. Check links after extraction.
- **Operations.** Separate API execution, log reads and preference table
  reads. Explain direct DML restrictions, eligible APEX items and explicit
  exclusions. Distinguish DEBUG on first installation from retained settings
  on upgrade, result-cache fallback from context caching, and generation of
  a no-op body from installation of shared objects. Recommend a fresh owner
  session and downtime when recompiling to limit package-state loss.
- **Guides.** Name UTC comparisons in alerts, direct changes to LOGGER_PREFS, new
  columns and silent insert failures before the upgrade.
- **Navigation.** Keep one set of Markdown guides for the repository and
  the unpacked release. Link readers directly to common tasks and provide
  a way back to the documentation index. The build guide stays in the
  repository because the archive does not include the build tools.
- **Images.** Ship the two banners and two logo sizes as local SVGs so
  offline readers see the same artwork. Allow only those four paths in
  the build to keep unrelated local images out of the archive.
- **Historical evidence.** Describe the implementations compared in each
  benchmark and retain the measurements, setup and limitations. Readers
  can interpret the results without access to the original Git history.
- **Decision records.** Give each [ADR](README.md) the same six sections.
  Readers can compare alternatives and consequences across development
  periods and find the checks for each decision. Keep superseded choices
  in this history when they explain a change in behavior.

### Keeping the reasoning with the code

- **Documentation and governance.** Explain AI assistance, feature-request scope, hosting and test availability.
  Maintain requirements, architecture and decision records alongside code.
  This preserves design context independently of the issue tracker. See
  [ADR-0001](ADR-PLSQL-LOGGER-0001-record-architecture-with-arc42-and-madr.md).
- **Decision traceability.** Keep rationale and reversals in the repository so losing a host, issue link or old commit
  does not remove the explanation. Record subsequent decisions with their
  compatibility impact and evidence. Keep release notes focused on changes
  users need to act on.
- **Reviewable guidance.** Keep internal review reports local. Document
  independent checks and maintainer responsibility in the
  [development note](../ai-assisted-development.md). Verify guide claims
  against implementation details including legacy levels, owner-only
  operations, unconverted timestamps, compile flags and plugin names.
  Keep the rationale and verification for each decision together, even
  when several attempts were needed to preserve 3.1.1 behavior.

---

[← Documentation](../README.md) · [Back to top](#decision-history-since-oraopensource-logger-311)

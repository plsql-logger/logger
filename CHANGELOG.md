[![](docs/assets/mini.svg) **PL/SQL Logger**](README.md) / [Documentation](docs/README.md)

# Changelog

## Unreleased

- Added a [log buffer](docs/logger-api.md#log-buffer) that keeps recent calls
  of a session in memory, even below the active level. An error handler can
  store this history with the error. Based on an idea by Patrick Barel.
- Added an optional [error history](docs/logger-api.md#automatic-error-history) for all
  sessions. An error then also stores the suppressed calls before it as rows, without any
  change to the application. Based on an idea by Patrick Barel.
- Added [levels per scope](docs/logger-api.md#set_scope_level) for all sessions,
  with an expiry. Based on an idea by Patrick Barel and Milco Numan.
- `validate_logger` now also fails for missing or disabled Logger triggers.

## 27.1.1

[Upgrade directly](docs/upgrade.md#supported-upgrade-paths) from PL/SQL Logger
27.1.0 or OraOpenSource Logger 3.1.1. If you are upgrading from 3.1.1, also
review the [27.1.0 upgrade considerations](#upgrade-considerations).

### Administrative access

In both PL/SQL Logger 27.1.0 and OraOpenSource Logger 3.1.1, users with
package `EXECUTE` could retain administrative access after the owner
restored `PROTECT_ADMIN_PROCS` to `TRUE`. With the PL/SQL function result
cache enabled, a concurrent `SERIALIZABLE` transaction could leave the
previous value in the shared cache. Other sessions could then change
global settings or purge logs. Installations that always kept the default
protection enabled were unaffected.

Administrative checks and `logger.status` now read the committed protection
setting independently of the caller's transaction. Commit changes to this
setting for them to take effect. Ordinary preference and log level reads
still use the cache. See [preference visibility](docs/operations.md#preference-visibility).

### Installation and validation

- `validate_logger` now raises an error naming Logger objects that remain
  invalid after recompilation. Previously, SQL*Plus could report only a
  warning and leave deployment scripts with a successful exit status.

### Operations and testing

- Added a [production checklist](docs/installation.md#production-checklist)
  covering storage, log levels, retention and scheduled maintenance.
- Enabled [private vulnerability reporting](https://github.com/plsql-logger/logger/security)
  on GitHub and documented how to report suspected vulnerabilities.
- Added optional Make targets for builds and tests. The scripts still work
  directly without Make.
- Added [direct upgrade tests](tests/README.md#release-checks-on-an-existing-database)
  for published release ZIPs. Test logs now identify database and client
  versions. Tests skip checks for unavailable features on Standard Edition 2.

## 27.1.0

The first public release of the fork supports a direct upgrade from
OraOpenSource Logger 3.1.1. The changes below compare those two versions.
See the [upgrade guide](docs/upgrade.md) for the procedure and the
[decision history](docs/adr/history.md) for the reasons behind the changes.

### Upgrade considerations

- Check the [database requirements](docs/requirements.md#database-compatibility).
  Logger targets Oracle Database 19c and the 23.x family. Use the latest
  patches. Support covers Release Updates published in the last twelve months.
- Plan a maintenance window. Finish active timers and stop writers before
  installing. Building the new `REF_ID` index can block writes. Check for
  custom columns named `REF_ID` or `ERROR_CODE` before upgrading.
- New `LOGGER_LOGS.TIME_STAMP` values use UTC. The installer leaves existing
  timestamps untouched. Review time filters and purge cutoffs before resuming
  jobs. Use the [optional conversion script](docs/upgrade.md#utc-timestamps-and-optional-conversion)
  only for historical rows that need it.
- Name columns in reports and archive jobs. The recent-log views change
  column order and omit custom columns. Alerts that parse `TEXT` for the
  Oracle error stack should read `CALL_STACK` and `ERROR_CODE`.
- Review [consumer grants](docs/installation.md#restrict-access-grants--synonyms).
  The regular upgrade from 3.1.1 revokes legacy UPDATE on `LOGGER_PREFS` and DELETE on
  `LOGGER_LOGS` from other users. Grant DELETE again if an archive job
  requires it. Reinstalling the fork preserves that grant. The no-op
  installer leaves grants unchanged.
- Review [error plugins](docs/plugins.md#errors-in-plugin) that depend on
  uncommitted caller data or propagate exceptions. Callbacks now run in
  their own transaction.
- Existing positional calls retain their argument order, including the
  second argument of `time_start` and the eighth of `ins_logger_logs`.
  Use named arguments for the new optional parameters.

### Added

- Function overloads of `log`, `log_error`, `log_permanent`, `log_warning`,
  `log_warn`, `log_information` and `log_info` return the inserted ID.
  The procedure forms remain available.
  [OraOpenSource #145](https://github.com/OraOpenSource/Logger/issues/145)
- [Session diagnostics](docs/logger-api.md#logging-diagnostics) expose
  `last_log_id`, `last_log_status`, `last_log_error_code` and
  `log_failure_count`. A skipped or failed insert clears the previous ID.
  A plugin or snapshot failure retains the committed ID.
- An indexed `REF_ID` links entries across a request. Set a session default
  with `set_ref_id`, override it on one call with `p_ref_id` and clear it
  with `clear_ref_id`. The table, recent-log views and plugin record also
  expose the nullable Oracle error number in `ERROR_CODE`.
- [Scope filters](docs/logger-api.md#scope-filters) accept case-insensitive
  LIKE patterns. `deny_scope` takes precedence over `allow_scope`.
  Remove a pattern with `unset_scope` or clear both lists with
  `clear_scope_filters`. Use `ok_to_log(p_level, p_scope)` to check the
  combined decision. The pattern lists are private.
  [OraOpenSource #165](https://github.com/OraOpenSource/Logger/issues/165)
- `reset_session` clears timers, filters, the reference ID, diagnostics,
  plugin state, strict mode and APEX exclusions at connection-pool boundaries.
  It leaves the client identifier and the caller's transaction intact.
- `time_start` accepts a scope. An explicit `p_level` controls both the
  threshold check and the recorded level on timer starts and stops.
  By default timers still check DEBUG and write TIMING.
  `time_stop_ds_interval` returns an `INTERVAL DAY TO SECOND`.
  [OraOpenSource #150](https://github.com/OraOpenSource/Logger/issues/150)
  [OraOpenSource #151](https://github.com/OraOpenSource/Logger/issues/151)
  [OraOpenSource #255](https://github.com/OraOpenSource/Logger/issues/255)
- `append_param` accepts a CLOB preview of 4,000 characters by default,
  up to 8,000 with `p_length`. Pass the full CLOB in `p_extra`.
  `rec_param.val` now holds up to 32,767 bytes.
  [OraOpenSource #249](https://github.com/OraOpenSource/Logger/issues/249)
  [OraOpenSource #176](https://github.com/OraOpenSource/Logger/issues/176)
- `g_logger_version_major`, `g_logger_version_minor` and
  `g_logger_version_patch` allow numeric comparisons alongside the
  version string.
  [OraOpenSource #129](https://github.com/OraOpenSource/Logger/issues/129)

### Changed

#### Log entries and error handling

- `log_error` keeps the supplied message in `TEXT` and defaults to SQLERRM
  inside an exception handler when the message is empty. Error stack,
  backtrace and live stack share the 4,000-byte `CALL_STACK` budget in that
  order. Outside a handler Logger uses the live stack.
- Caller discovery adapts the `UTL_CALL_STACK` traversal proposed by
  nicetheory in [OraOpenSource PR #237](https://github.com/OraOpenSource/Logger/pull/237).
  `UNIT_NAME` holds the full `OWNER.PACKAGE.SUBPROGRAM` name. Review
  filters on short names.
  [OraOpenSource #207](https://github.com/OraOpenSource/Logger/issues/207)
  [OraOpenSource #259](https://github.com/OraOpenSource/Logger/issues/259)
- Messages above 4,000 bytes move to `EXTRA` even with a widened `TEXT`
  column. Existing extra content and parameters precede the message.
  New installations use `CACHE LOGGING` for `EXTRA` and APEX `ITEM_VALUE`.
  Upgrades preserve existing [LOB storage](docs/operations.md#storage-of-large-values).
- `LOGGER_LOGS_5_MIN` and `LOGGER_LOGS_60_MIN` filter in UTC, display
  server-local time in `TIME_STAMP` and expose the stored timestamp as
  `TIME_STAMP_UTC`. All three views list `SCOPE` first.
  `LOGGER_LOGS_TERSE` calculates age in UTC.
  [OraOpenSource #199](https://github.com/OraOpenSource/Logger/issues/199)
  [OraOpenSource #219](https://github.com/OraOpenSource/Logger/issues/219)
- The error callback receives the stored row values in `rec_logger_log`,
  including the exact UTC timestamp, normalized scope, reference ID,
  error code and full `EXTRA`.
  [OraOpenSource #102](https://github.com/OraOpenSource/Logger/issues/102)
- Synchronous callbacks commit on success and roll back pending work on
  failure. By default the caller gets the original ID and Logger attempts
  to write a separate ERROR entry for the failed plugin. Opt into exception
  propagation with `set_plugin_strict`. The main row stays committed.
- `log_apex_items` now includes a query for the snapshot in its default
  message. Only `%s1` expands to the log ID. Snapshot capture reads the
  APEX application and session IDs directly from package variables.
  [OraOpenSource #148](https://github.com/OraOpenSource/Logger/issues/148)
  [OraOpenSource #120](https://github.com/OraOpenSource/Logger/issues/120)

#### Preferences and maintenance

- `set_pref` accepts system and custom preferences. Use `set_pref` and
  `set_level` for changes. In regular installations, direct INSERT and
  UPDATE on `LOGGER_PREFS` raise ORA-20001 even for the owner.
  [OraOpenSource #184](https://github.com/OraOpenSource/Logger/issues/184)
- Global level lookups use the PL/SQL function result cache. Without
  it, each lookup reads the tables. Client overrides expire on access
  even without the cleanup job. Omitting
  `p_include_call_stack` copies the global setting on insert and update.
  A global `set_level` ignores the flag after validation.
- `set_level` accepts mixed case and surrounding spaces. TIMING remains
  a valid threshold. On upgrade the global level stays unchanged except
  for the deprecated APEX and SYS_CONTEXT levels, which map to DEBUG.
  The 3.1.1 name converter still requires exact names.
- Seven level-specific `PURGE_AFTER_DAYS_*` preferences take precedence
  over an explicit retention period, which overrides the global default.
  The [purge minimum](docs/logger-api.md#purge) still determines eligibility.
  Normal purge excludes PERMANENT.
  The preference names come from mscalone's
  [OraOpenSource PR #260](https://github.com/OraOpenSource/Logger/pull/260).
- Purge reads one committed policy and validates all eligible cutoffs
  before deleting. It removes rows strictly older than midnight UTC minus
  the applicable days. Each level commits separately, so a later error
  can leave earlier deletions committed.
- Positive fractional retention and client lifetime preferences round up
  on write and upgrade. Zero, negative and malformed values stop migration.
  Direct purge arguments require positive whole days. Explicit client
  lifetimes accept fractional hours and zero for immediate expiry.
- `CREATE JOB` is optional. Upgrades preserve job schedules, custom actions
  and enabled states. A newly created purge job waits at least 24 hours
  before its first run. `status` reports missing or disabled jobs and names
  the [maintenance procedures](docs/operations.md#maintenance) for external scheduling.

#### Installation and removal

- Connect as the owner. Regular and no-op installers and uninstall set
  `NLS_COMP=BINARY` for their session. The installers set `PLSQL_CCFLAGS`.
  Use a dedicated SQLcl or SQL*Plus session.
- [Schema checks](docs/installation.md#before-running-a-script) detect
  conflicting objects, incompatible sequences and required extra columns
  without usable defaults. Regular installations check index definitions
  and accept equivalent indexes with different names or trailing columns.
- Upgrades accommodate partitioned log tables, local or renamed keys,
  a renamed or intentionally removed APEX foreign key, unvalidated level
  constraints and a custom `BI_LOGGER_LOGS` trigger. Unchanged level
  constraints no longer require a full table scan on reinstall.
- Sequence checks allow other consumers and account for RAC instance
  caches and scalable sequences. Uninstall checks job actions before removal and can resume
  after interruption.
- Both installers install the real package before its dependents and
  preserve existing source until replacement. Rerunning the installer
  repairs an interrupted `LOGGER_PREFS_PK` migration.
- The [no-op installer](docs/installation.md#no-op-option-for-production-environments)
  validates legacy numeric settings and updates tables, triggers and views.
  Only the regular installer provisions sequences, secondary indexes,
  configuration procedures and jobs. Existing jobs cannot perform
  maintenance while the no-op package is active.

### Fixed

- A failed autonomous log insert rolls back its own work and reports
  failure through session diagnostics without aborting the caller.
  Validation and administration errors can still raise exceptions.
  [OraOpenSource #197](https://github.com/OraOpenSource/Logger/issues/197)
- Recursive plugin calls and plugin diagnostics leave the original error
  ID visible to the caller. Cancelling a callback no longer prevents
  later callbacks or session reset. Setting the plugin to `NONE` stops
  dispatch even when plugin support is compiled in.
- Long error stacks and backtraces truncate at character boundaries.
  `sprintf` processes the original format once, preserves placeholders
  in substituted values, distinguishes `%s10` from `%s1` and handles
  multibyte text up to the PL/SQL limit. `%d` still works like `%s`.
  `append_param` preserves existing entries in sparse collections.
- Timers measure elapsed time in UTC even across offset changes. Suppressed
  log entries no longer prevent timer state changes. Restarting a name
  replaces its timestamp. One stop consumes it. Indentation stays bounded
  above 100 active timers.
  [OraOpenSource #222](https://github.com/OraOpenSource/Logger/issues/222)
- Timer output preserves elapsed days and omits the decimal point for
  whole seconds. `date_text_format` accepts a reference date, describes
  future times with “in” and returns NULL for unknown dates. One-argument
  calls still use SYSDATE.
- Scope filters and timers survive changes to `NLS_SORT` and `NLS_COMP`.
  If timer names become equal, the latest start wins. Client identifiers,
  preference names and system values retain exact spelling under linguistic
  comparisons. Similar custom types cannot change system settings.
- Invalid thresholds make `ok_to_log` return FALSE and stop purge before
  deletion. Explicitly setting a missing global LEVEL restores it.
  `validate_logger` reports missing required preferences before recompiling.
  Both installers reject invalid call-stack flags. The regular installer
  and `validate_logger` reject malformed plugin names, including parts
  longer than 128 bytes, before changing schema objects.
- Switching back from no-op restores trigger behavior. Validation repairs
  affected triggers. Reconfiguration refreshes debug flags and the
  generated no-op package supports debug builds.
- APEX capture skips snapshots after a failed main insert. Snapshot
  failures preserve the committed row and original message. Messages over
  4,000 bytes can still produce snapshots. Updates preserve item row IDs.
  Without APEX the diagnostic entry respects the requested level.
- `log_userenv` handles 4,000-byte values and numbered SQL fragments in
  audit handlers. `get_character_codes` labels line feed and carriage
  return correctly.
- `status` recognizes mixed-case format names, routes HTML and HTTP
  through HTP and distinguishes jobs that call another schema's Logger.
  Use DBMS_OUTPUT for plain text.

### Security

- Package execution, log access and APEX snapshot access have separate
  grants. Reader scripts grant READ. Legacy write privileges alone no
  longer confer read access.
- New installations keep `PROTECT_ADMIN_PROCS` enabled. Upgrades preserve
  the configured policy. Any package consumer can still manage temporary
  overrides for any client identifier, affecting all sessions that share
  it. With protection disabled, consumers can change global levels and
  purge logs.
  [OraOpenSource #212](https://github.com/OraOpenSource/Logger/issues/212)
  [OraOpenSource #60](https://github.com/OraOpenSource/Logger/issues/60)
- Only the installation owner may select an error plugin or run
  `logger_configure` or `validate_logger`, even with delegated administration. Logger checks
  [plugin identifiers](docs/plugins.md#configuration) independently of
  session language settings. Only the preference trigger can call
  `can_update_logger_prefs`.
- [APEX snapshots](docs/logger-api.md#log_apex_items) restrict page items
  to known unrestricted, unencrypted controls and omit password fields.
  Only unrestricted application items qualify. Use `exclude_apex_item`
  to suppress individual names for the session.
  [OraOpenSource #239](https://github.com/OraOpenSource/Logger/issues/239)
- CGI capture omits common credential headers. `append_sensitive_param`
  records a label without the value. `status` escapes dynamic content
  in SQL Developer and HTTP output.

### Deprecated

- Remove calls to `null_global_contexts` and the debug helper
  `save_global_context`. Stop relying on `g_context_name`.
- Omit `p_params` for a fresh empty collection or use a local
  `tab_param` instead of writing to `gc_empty_tab_param`.
  Read the callback argument directly in place of `get_plugin_rec`.
  Run `@scripts/sqlplus_format.sql` in the client in place of `sqlplus_format`.

### Removed

- Logger no longer creates or uses a Global Application Context. It needs
  no `CREATE ANY CONTEXT` privilege or context recreation after
  [Data Pump](docs/operations.md#data-pump). Upgrades leave old contexts
  and privileges intact. The optional [DBA cleanup](docs/upgrade.md#optional-dba-cleanup)
  defaults to preview and leaves grants untouched.
  [OraOpenSource #82](https://github.com/OraOpenSource/Logger/issues/82)
  [OraOpenSource #128](https://github.com/OraOpenSource/Logger/issues/128)
- The `Using Context` status field and the compile flags for context,
  legacy RAC, extended TEXT and Flashback are gone.
  Logger keeps nullable `SCN` and historical values in place.
  New entries leave it NULL. See [SCN compatibility](docs/upgrade.md#legacy-scn-column).
- In debug builds, `is_integer` replaces `is_number` and rejects NULL,
  decimals and exponent notation. Debug helpers include `normalize_unit_name`
  and `format_timer`.

### Build and testing

- Build from a checkout with a connection string and an empty schema.
  The build checks the schema, validates regular and no-op installations,
  tests removal and scans the complete SQL client log before packaging.
  Generated releases stay outside version control.
  [OraOpenSource #194](https://github.com/OraOpenSource/Logger/issues/194)
  [OraOpenSource #214](https://github.com/OraOpenSource/Logger/issues/214)
- The ZIP includes the installers, maintenance scripts, offline guides
  with examples, changelog, contributor and test instructions, and VERSION.
  The optional UTC migration and legacy context cleanup run separately.
- [Integration and performance tests](tests/README.md) accept database
  connections directly. Optional Podman runners use Oracle Free and
  Autonomous Database Free images, isolate parallel runs and check resource
  ownership during cleanup. The local 3.1.1 fixture serves as the upgrade
  and compatibility reference.
- Coverage includes restricted owners, separate consumers, SQLcl and
  SQL*Plus, real APEX sessions, Data Pump, transaction isolation and
  executable documentation examples. On 23.x the existing `tochar` and
  `append_param` overloads also handle native SQL BOOLEAN.

---

[← Documentation](docs/README.md) · [Back to top](#changelog)

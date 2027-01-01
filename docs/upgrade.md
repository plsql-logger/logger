[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Upgrade guide

[Supported paths](#supported-upgrade-paths) · [Steps](#upgrade-steps) · [Rollback](#return-to-311) · [UTC](#utc-timestamps-and-optional-conversion) · [DBA cleanup](#optional-dba-cleanup)

Use the regular installer for both an update and an upgrade from
OraOpenSource Logger. For changes since 3.1.1, see [why upgrade](why-upgrade.md).

Check the [database requirements](requirements.md#database-compatibility)
and back up the installation before running any DDL. Read
[Before running a script](installation.md#before-running-a-script) as well.

## Supported upgrade paths

| Installed version | Direct upgrade to 27.2.0 |
| --- | --- |
| PL/SQL Logger 27.1.0 or 27.1.1 | Follow the [update instructions](#updating-from-271x). |
| OraOpenSource Logger 3.1.1 | Follow all [upgrade steps](#upgrade-steps). You can skip the versions in between. |

Earlier upstream versions and interim development builds are outside the
supported upgrade path.

Run `@logger_install.sql` as the existing owner during downtime. You can
rerun the installer after resolving an interrupted migration. Review
[API compatibility](why-upgrade.md#upgrade-cost-and-compatibility) and
[UTC timestamps and optional conversion](#utc-timestamps-and-optional-conversion)
before migrating a schema with historical logs.

### Updating from 27.1.x

No application changes or log conversion are needed. Keep the existing schema.
Do not uninstall Logger or rerun the UTC migration on rows already stored in UTC.

1. Schedule downtime, back up the schema and record its settings and grants
   as in steps 2–4 below. Commit or roll back pending configuration changes.
2. Run `@logger_install.sql` from the unpacked **27.2.0** ZIP as the existing owner.
   The installer preserves configured levels, retention, custom preferences
   and the error plugin. Review direct grants first. The installer revokes
   `UPDATE` on `LOGGER_PREFS` but retains an explicit `DELETE` on `LOGGER_LOGS`
   for installations already on 27.1.x. It adds the table `LOGGER_SCOPE_LEVELS`
   and two columns to `LOGGER_PREFS`. The new features stay off until you configure them.
3. In a new owner session, run `exec validate_logger` and `exec logger.status`.
   Confirm version 27.2.0 and the intended administrative protection.
   Check the error plugin and application access, then resume jobs and traffic
   as in steps 7–8. See [preference visibility](operations.md#preference-visibility).
4. If you need to go back, restore the backup during downtime.
   Preserve any new logs separately first. The 3.1.1 context and timestamp
   instructions do not apply here.

## Plan an application maintenance window

Schedule the Logger upgrade and any optional history conversion in the same
application downtime. Replacing the package can invalidate dependent PL/SQL
objects and discard session state, including active timers. Finish timed work
before the upgrade. Drain pooled sessions and stop background writers on every
instance. Pause scheduled cleanup so the legacy ID boundary stays stable.

An upgrade from 3.1.1 does not rewrite log rows. It reads `LOGGER_LOGS` once
to build the index on `REF_ID` in the owner's default tablespace, which blocks writers. The new index is empty
because old rows have no reference ID. If the check on `LOGGER_LEVEL` does not yet
allow all current levels, the installer replaces it and Oracle validates every row once. An open transaction
on the table makes the installer wait or stops it with ORA-00054, depending on the
statement. End the transaction. If the installer stopped, run it again.

After the upgrade, check Logger and dependent application objects, reconnect
the pool and start new timers. Verify a new log entry before resuming normal
traffic and maintenance. From 27.1.0, new timers measure elapsed time in
UTC, including across daylight-saving transitions. Converting historical
timestamps cannot correct durations already recorded by earlier versions.

## Upgrade steps

These steps cover 3.1.1. Try the upgrade on a copy of the schema first. Replace `LOGGER_USER`, `APP`
and the example values with your own.

1. **Adjust your own code** that reads or changes Logger tables. Alerts and reports
   on `LOGGER_LOGS.TIME_STAMP` must compare with `sys_extract_utc(systimestamp)`. Deploy the changes during the upgrade,
   because 3.1.1 stores local time.
   See [all changes](why-upgrade.md#upgrade-cost-and-compatibility). Only the owner can
   select the error plugin and run `logger_configure` or `validate_logger`. Check
   [your own columns and preference values](installation.md#checks-on-an-existing-installation),
   because some stop the installer.

2. **Stop the applications** and background writers on every instance, then export
   the schema. A DBA needs a directory object with enough space.

   ```sh
   expdp system schemas=LOGGER_USER directory=DATA_PUMP_DIR dumpfile=logger311.dmp logfile=logger311_exp.log
   ```

   Check the export log for errors before you continue. It is the only way back.

3. **Record the current state** as the owner. Keep the output.

   ```sql
   spool logger_before.log
   select job_name, enabled, repeat_interval, next_run_date from user_scheduler_jobs;
   select grantee, table_name, privilege from user_tab_privs_made order by 1, 2, 3;
   select pref_name, pref_value from logger_prefs order by 1;
   select max(id) as last_legacy_id from logger_logs;
   select object_type, object_name from user_objects where status <> 'VALID';
   spool off
   ```

   A DBA also runs the query on `DBA_OBJECTS` from step 7. Objects that are already
   invalid now are not a result of the upgrade.

4. **Pause enabled jobs** before the upgrade. Run only the commands for
   jobs that exist and are enabled. Keep them paused through any UTC
   conversion. Locking the owner account does not stop scheduled runs.
   The installer preserves disabled jobs.

   ```sql
   exec dbms_scheduler.disable('LOGGER_PURGE_JOB')
   exec dbms_scheduler.disable('LOGGER_UNSET_PREFS_BY_CLIENT')
   ```

   **If you removed the purge job to keep all logs**, protect the history
   before step 6. With `CREATE JOB` or `CREATE ANY JOB`, the installer
   creates missing jobs enabled. A new purge job waits at least 24 hours
   from creation. Existing jobs get no extra delay. For indefinite retention,
   avoid relying on someone disabling the job within that window. If
   `LOGGER_PURGE_JOB` is absent and the owner has job creation privileges,
   create it disabled as the owner before installing.

   ```sql
   begin
     dbms_scheduler.create_job(
       job_name => 'LOGGER_PURGE_JOB',
       job_type => 'PLSQL_BLOCK',
       job_action => 'begin logger.purge; end;',
       start_date => systimestamp,
       repeat_interval => 'FREQ=DAILY; BYHOUR=1',
       enabled => false);
   end;
   /
   ```

5. **Convert old timestamps** if you want to. See
   [UTC timestamps and optional conversion](#utc-timestamps-and-optional-conversion).

6. **Run the installer** in a new owner session. It ends the session on errors.

   ```sql
   spool logger_upgrade.log
   @logger_install.sql
   ```

   Then deploy your adjusted code from step 1.

7. **Check the result** in a new owner session. `log_error` also calls
   your error plugin. The status must be `STORED`. `PLUGIN_FAILED` means that the entry
   is there, but [the plugin failed](plugins.md#errors-in-plugin). `SKIPPED` means that your level is `OFF` or `PERMANENT`,
   so the plugin was not tested. The second query should return no new rows compared
   with step 3.

   ```sql
   exec logger.log_error('upgrade check')
   select logger.last_log_status, logger.last_log_error_code from dual;
   select object_type, object_name from user_objects where status <> 'VALID';
   ```

   A DBA checks the application schemas. Oracle recompiles invalid objects on their
   next use. `dbms_utility.compile_schema('APP', false)` does it in advance.

   ```sql
   select owner, object_type, object_name from dba_objects
    where status <> 'VALID' and owner in ('APP');
   ```

8. **Resume only the jobs recorded as enabled in step 3.** Skip the
   corresponding command for each absent or disabled job. Leave a purge job
   created in step 4 disabled. Check [inherited schedules](operations.md#maintenance)
   and review retention before starting the applications. To see the next
   scheduled runs, repeat the job query from step 3 after enabling the jobs.

   ```sql
   exec dbms_scheduler.enable('LOGGER_PURGE_JOB')
   exec dbms_scheduler.enable('LOGGER_UNSET_PREFS_BY_CLIENT')
   ```

9. **Clean up old contexts** only when you no longer need the way back. See
   [Optional DBA cleanup](#optional-dba-cleanup).

## Return to 3.1.1

There is no downgrade script. The way back is the export from step 2. **All log
entries written after the export are lost**, so save them first if you need them.
Their times are UTC, unlike the entries in the export.
Keep the old context and the `CREATE ANY CONTEXT` grant until then, because
3.1.1 needs both.

1. Stop the applications and pause the jobs.
2. Run `@uninstall_logger.sql` as the owner. It removes the Logger objects
   including all logs. Your own objects, such as an error plugin, remain. It stops
   before the first change if other tables have foreign keys to the Logger tables or
   a Logger job has a changed action. Remove or rename these first. The owner sees
   foreign keys of other schemas only with access to their tables, so let a DBA check
   `DBA_CONSTRAINTS` before.
3. Import the export as a DBA.

   ```sh
   impdp system schemas=LOGGER_USER directory=DATA_PUMP_DIR dumpfile=logger311.dmp logfile=logger311_imp.log
   ```

   ORA-31684, ORA-39111 and ORA-39151 are expected for the user and your own
   objects, because these still exist. Investigate any other error.
4. Recompile as the owner and compare the result with the state you recorded. Then check
   the jobs and start the applications in the version for 3.1.1.

   ```sql
   exec dbms_utility.compile_schema(user, false)
   select object_type, object_name from user_objects where status <> 'VALID';
   ```

## Legacy SCN column

`LOGGER_LOGS.SCN` remains a nullable `NUMBER` for compatibility with 3.1.1.
Upgrades preserve recorded SCNs. New Logger entries leave the column null.
If an earlier installation removed the column or marked it unused, the
installer adds an empty column. It cannot recover previously discarded values.

## Global Application Context

Logger uses the PL/SQL function result cache for preferences. Without it,
as on Standard Edition 2 (SE2), each level check reads the preference
tables. This can increase the cost of calls that produce no log entry.
Logger checks client override expiry on every lookup.

We measured the same Logger build on Oracle Free 23.26.3 with the cache
enabled and bypassed. The table shows median microseconds per operation.

| Operation | Cache enabled | Cache bypassed |
| --- | ---: | ---: |
| Suppressed log call without a client identifier | 3.88 | 15.27 |
| `ok_to_log` check for DEBUG with a client identifier, no override and global ERROR | 9.01 | 39.65 |

An [earlier build of this fork](adr/history.md#why-the-global-application-context-was-retired)
using the global application context took 5.97 µs per suppressed log call
in a separate test. On SE2 19.33 a suppressed log call of 27.1.0 took 12.9 µs and the
`ok_to_log` check without a client identifier 13.7 µs. We did not compare these
results directly with OraOpenSource Logger 3.1.1. If your application makes frequent
calls at disabled levels, repeat the [cache measurements](adr/history.md#measuring-the-integrated-cache)
on your target database before upgrading.

Installation, reconfiguration and removal leave application contexts and
existing `CREATE ANY CONTEXT` grants alone. New owners need no such privilege.
Running `validate_logger` replaces legacy compile flags on the specification and
body. Monitoring scripts can stop parsing the retired `Using Context` field
in `logger.status`.

Remove calls to `logger.null_global_contexts` when convenient. It remains callable
and does nothing. Session diagnostics such as `SYS_CONTEXT('USERENV', ...)`, request
state and client identifiers are unaffected. A DBA can
[remove legacy contexts](#optional-dba-cleanup) after the upgrade. See the
[reasons for this change](architecture.md#why-logger-retired-the-global-application-context).

## UTC timestamps and optional conversion

From 27.1.0, Logger writes UTC into `LOGGER_LOGS.TIME_STAMP`. Upgrades and
reinstalls leave existing timestamps untouched. **No conversion is required
to install Logger.** If the history already uses UTC, skip conversion.

Views and purge treat every row as UTC. Unconverted local times can therefore
appear shifted, fall outside a recent-log window or cross a purge boundary
early or late. `LOGGER_LOGS_5_MIN` and `LOGGER_LOGS_60_MIN` expose the stored
value as `TIME_STAMP_UTC` and display `TIME_STAMP` in the server's local time. Retention
does not necessarily clear all history. By default ERROR, WARNING and
INFORMATION remain, and normal purge always preserves PERMANENT entries.

### Converting a legacy history once

Use `scripts/migrate_logger_logs_utc.sql` from the release ZIP only if all
selected timestamps use one known source zone. The 3.1.1 writer stored
`SYSTIMESTAMP` in a plain `TIMESTAMP` column. Confirm the historical source
zone independently. The stored values contain no offset and `DBTIMEZONE`
may differ from the host zone. A region such as `Europe/Berlin` accounts for
seasonal changes. A fixed offset such as `+01:00` does not.

1. Back up the data. Stop all writers on all instances and pause scheduled
   maintenance. Prefer conversion **before** the upgrade. As the owner,
   record the inclusive last legacy ID while writes are stopped.

   ```sql
   select max(id) as last_legacy_id from logger_logs;
   ```

2. To convert **after** the upgrade, use the same saved ID. The first
   upgrade also prints `LOGGER_LOGS max ID before install` in its output.
   Save that first value. The final `Logger version ... installed.` row
   follows other UTC writes, and a reinstall prints a newer maximum.
   Never deduce the cutoff by subtracting one from the installation ID.
   Verify that no UTC rows fall inside the range. Cached sequences across
   instances, imported IDs and concurrent writers can invalidate an ID
   boundary. Skip this script if the boundary or source zone is uncertain.

3. In a dedicated SQLcl or SQL*Plus owner session, substitute your confirmed
   zone and ID for the example values. Check the preview count and UTC range.

   ```sql
   @scripts/migrate_logger_logs_utc.sql Europe/Berlin 12345 PREVIEW
   ```

4. Once satisfied, apply the conversion to `ID <= 12345` and inspect the
   results in that session.

   ```sql
   @scripts/migrate_logger_logs_utc.sql Europe/Berlin 12345 APPLY
   select id, time_stamp from logger_logs where id <= 12345 order by id desc
     fetch first 10 rows only;
   ```

5. Explicitly `COMMIT` to keep the conversion or `ROLLBACK` to discard it
   before running DDL, the installer or leaving the session. Resume writers
   only after the upgrade and conversion are complete.

The script disables autocommit. Local times from the repeated hour in autumn are
ambiguous. The script treats them as standard time, so some of these entries can
be one hour off. A numeric offset such as `+01:00` works only if **every
selected row** used that offset. Never substitute a single offset for a region
across daylight-saving changes. If in doubt, leave the history unchanged. The
update runs in one transaction and changes every selected row and its index entry.
Measure the duration, undo and redo on a copy and size the undo tablespace and
the archive log area accordingly. A log table partitioned by TIME_STAMP needs
`alter table logger_logs enable row movement` first. **Never apply it
twice to the same rows.** There is no migration marker. If a committed
conversion was wrong, recover from the backup.

## Optional DBA cleanup

**Leaving the old contexts in place is safe for Logger.** Neither the
upgrade nor uninstall drops a namespace or revokes `CREATE ANY CONTEXT`.
The upgrade removes legacy object grants for UPDATE on LOGGER_PREFS and
DELETE on LOGGER_LOGS. See
[Restrict access](installation.md#restrict-access-grants--synonyms).

Logger 3.1.1 used the first 23 characters of the owner name plus `_LOGCTX`.
Development builds used the first 121 bytes plus the same suffix.
The two names can coincide. A truncated prefix can also belong to a
different schema.

Wait until you no longer need to [return to 3.1.1](#return-to-311). Then confirm that no other application
uses the bindings. Stop concurrent DDL and use a dedicated DBA session in
the correct PDB. The script reads `DBA_CONTEXT`, `DBA_OBJECTS` and
`DBA_SOURCE`. Removal requires `DROP ANY CONTEXT`. Keep these privileges
with the DBA. Use a trusted, ordinary unquoted ASCII owner name, up to 128
bytes. Review quoted or non-ASCII names manually.

**Preview** from the unpacked release with SQLcl or SQL*Plus. Substitute
the original owner even if the account has since been dropped.

```sql
@scripts/cleanup_logger_contexts.sql LOGGER_USER
```

Check the container and each reported binding. Both candidates must be
absent or point to the named owner's `LOGGER` package with type
`ACCESSED GLOBALLY`. Any conflict blocks removal of both. If the package
is present, the script requires a valid spec with the deprecation marker
for `g_context_name`. A modified spec can require manual review.

**Apply** only after reviewing the preview. Oracle commits DDL. Each drop
is permanent and a later error can leave the first drop committed.

```sql
@scripts/cleanup_logger_contexts.sql APPLY:LOGGER_USER
```

The script rechecks each binding immediately before removal. Oracle drops
by name, so keep other DDL stopped until the script completes. Run preview
again to confirm the result. Missing contexts are harmless on repeat runs.

**Old grants.** Dropping a context leaves `CREATE ANY CONTEXT` intact.
Review direct and role grants and other applications in the owner schema.
A DBA can revoke an unused direct grant separately. Logger never needs
that privilege again unless you reinstall a legacy version that requires it.

---

[← Documentation](README.md) · [Back to top](#upgrade-guide) · [Operations guide →](operations.md)

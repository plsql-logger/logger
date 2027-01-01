[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Installation guide

[Before you start](#before-running-a-script) · [Production](#production-checklist) · [New schema](#install-into-a-new-schema) · [Existing schema](#install-into-an-existing-schema) · [No-op](#no-op-option-for-production-environments) · [Uninstall](#uninstall)

Upgrading from OraOpenSource Logger 3.1.1? Read [Before running a script](#before-running-a-script),
then follow the [upgrade guide](upgrade.md). Settings, maintenance and Data Pump are
covered in [operations](operations.md).

For a first look, [install into an existing schema](#install-into-an-existing-schema)
of a development database. Read the whole guide before you install Logger elsewhere. The [best practices](best-practices.md) show how to use it in application code.

## Before running a script

Start SQLcl or SQL*Plus in the directory of the unpacked release, so that
`@scripts/...` finds its files. In a multitenant database, connect to the
pluggable database.

Connect directly as the installation owner for regular and no-op installs,
upgrades, validation, owner grants and removal. An administrator switching
CURRENT_SCHEMA will be rejected. Use a dedicated SQLcl or SQL*Plus session.
The regular, no-op and uninstall scripts exit on SQL errors, as do
`create_user.sql` and the grant and synonym scripts. The optional UTC
migration is interactive. Check the result and explicitly COMMIT or
ROLLBACK before leaving the session. Successful DDL commits independently, so
schedule downtime, stop competing DDL and review any partial changes before
retrying. Use trusted script arguments only.

ORA-20041 signals an owner or schema conflict. Inspect the named object
before retrying. The installers keep a Logger job with a custom action, the
uninstall script refuses to drop it.
Checks compare known Logger structures and source markers. They cannot prove
who created an object. ORA-20042 identifies an index conflict or a missing required
index during validation. An equivalent visible, valid, nonunique B-tree
index in the expected column order can have another name or further columns at the end. Resolve conflicts
manually. The no-op build skips these index requirements.

### Checks on an existing installation

Skip this section for a fresh installation.

Check any custom columns on the four Logger tables before upgrading.
The regular and no-op installers and `validate_logger` reject additional
`NOT NULL` columns without a default, including invisible columns. A
literal `DEFAULT NULL` or `DEFAULT ''` also fails. The error names the
table and column. Make the column nullable or supply a suitable non-null
default. A custom trigger alone does not satisfy this check.

A partitioned `LOGGER_LOGS` is accepted, including subpartitions, local indexes
and a primary key on `ID` and `TIME_STAMP`. The installer creates missing indexes
as local ones. The foreign key from `LOGGER_LOGS_APEX_ITEMS` may be missing or
disabled, because Oracle otherwise refuses to drop a partition. Remove the
related APEX items yourself in that case.

The keys of the two log tables may have other names. The installer stops before the first
change if you altered another column, key or check constraint that Logger requires, or
renamed such a check on `LOGGER_PREFS_BY_CLIENT_ID`. Restore the 3.1.1 definition, then
run the installer again.

Identity and virtual columns are allowed. The check does not evaluate
default expressions or perform a trial insert. Verify custom expressions,
constraints and triggers separately in a test schema. A default expression
that returns NULL at runtime can still cause an insert to fail.

On an upgrade or reinstall with data, the installer consumes a sequence
value for each populated log table to check for collisions. Gaps are normal.
The collision check cannot guarantee future capacity. A finite MAXVALUE
limits the remaining IDs even when the sequence passes validation.
Monitor both Logger sequences. On exhaustion, a main insert reports
`INSERT_FAILED` and error code -8004. Review the sequence limits and
existing IDs before extending capacity. Never cycle back into used IDs.
Investigate stale or missing sequences before retrying. Numeric retention
and client expiry settings must be positive. An upgrade rounds positive
fractions up, including comma decimals such as `6,01` (7 days). Zero,
negative values and unreadable text such as `abc` stop the upgrade with
the preference name. So do `PROTECT_ADMIN_PROCS` and `INCLUDE_CALL_STACK` with a text other
than `TRUE` or `FALSE`, which 3.1.1 treated as `FALSE`. Review any existing
one-day settings if earlier software accepted negative fractions.

The regular installer and `validate_logger` check `PLUGIN_FN_ERROR` before
changing schema objects. Use `NONE` or an [unquoted local procedure name](plugins.md#configuration).
Each part may contain up to 128 ASCII bytes. The entire name, including
dots, must fit in `LOGGER_PREFS.PREF_VALUE` (`VARCHAR2(255)`). Quoted names,
database links and overlong parts stop the check with ORA-20041. Correct
the stored value as the owner before retrying. The check verifies the
name only. Use the [upgrade check](upgrade.md#upgrade-steps) to exercise
the callback. The no-op installer skips this check until you switch back
to the regular installation.

## Production checklist

Before applications start writing to a regular Logger installation, check the following.

- **Storage.** Choose a dedicated tablespace or set a finite quota for the
  Logger owner on a shared tablespace. Monitor both quota usage and
  [free space](operations.md#space-and-memory-limits).
- **Log level.** A fresh installation starts at `DEBUG`. Choose a
  [global level](operations.md#configuration) that suits your workload.
  A common starting point is `ERROR`, with temporary client overrides for
  troubleshooting.
- **Retention.** By default, purge removes `DEBUG`, `TIMING`, `SYS_CONTEXT`
  and `APEX` entries older than 7 days, measured from midnight UTC.
  `INFORMATION`, `WARNING` and `ERROR` accumulate indefinitely under this
  policy. Both `purge` and `purge_all` preserve `PERMANENT` entries.
- **Maintenance.** Run `exec logger.status` as the owner. Verify the
  [purge and client cleanup schedules](operations.md#maintenance) and
  monitor successful runs. Schedule missing or disabled jobs externally
  if you need that cleanup.

## Install into a new schema

Run `create_user.sql` as a provisioning administrator only for a new owner.
An existing name aborts creation. If the privilege grant fails, the new
account remains for administrative review.

For a restricted owner, ask your DBA for a schema with quota and the base privileges
in [the next section](#install-into-an-existing-schema).

The optional `create_user.sql` helper grants `CREATE JOB` and **unlimited quota**
on the default tablespace you specify. Its password argument may remain in
your SQL client's command history. If your client records commands, use your
DBA's secure provisioning process instead.

1. Connect with SQLcl, SQL*Plus or SQL Developer as SYSTEM or a user with the DBA role.
2. Run:
   ```sql
   @create_user.sql <schema_name> <default_tablespace> <temp_tablespace> <password>
   ```
   Example:
   ```sql
   @create_user.sql LOGGER_USER USERS TEMP mypassword
   ```
3. Connect to the database as the newly created user.
4. Continue with [the next section](#install-into-an-existing-schema).

## Install into an existing schema

1. The schema owner needs tablespace quota and the following privileges.
   A DBA can grant any that are missing.

   ```sql
   grant create session, create view, create table, create sequence,
         create trigger, create procedure to existing_user;
   ```

   The Scheduler grant is optional.

   ```sql
   grant create job to existing_user;          -- scheduled maintenance
   ```

2. Connect as the schema owner and run the installer. No SYS connection is required.

   ```sql
   @logger_install.sql
   ```
3. A fresh regular installation starts at **DEBUG**. An upgrade preserves the
   global level except for `SYS_CONTEXT` and `APEX`, which become `DEBUG`.
   Existing client overrides keep their levels. See [Logger levels](logger-api.md#logger-levels).

## Restrict access (grants & synonyms)

Logger does not need access to your data. Your application only needs access to
Logger. If a security policy keeps third-party code out of application schemas,
[install Logger into its own schema](#install-into-a-new-schema) and grant access.

Run only the required scripts as the installation owner. Each accepts a
trusted, unquoted database user or role name. PUBLIC and self-grants
are rejected. Inspect existing grants after a failure because earlier
grants may already have committed. Package execution allows logging and
other public APIs, including preference reads. It grants no table access.
Administrative procedures require the owner by default.

```sql
@scripts/grant_logger_to_user.sql APP_WRITER
@scripts/grant_logger_reader.sql LOG_READER
@scripts/grant_logger_apex_reader.sql APEX_AUDITOR
```

The reader script grants READ on LOGGER_LOGS and the three log views.
Neither the writer nor the reader script grants access to the preference
tables. If an operator needs direct queries, the owner can grant
`READ ON LOGGER_PREFS` and `READ ON LOGGER_PREFS_BY_CLIENT_ID` separately.
Synonyms do not confer privileges. Stored PL/SQL and APEX pages ignore roles, so
grant directly to their schema. Existing SELECT grants survive an upgrade.
Grant APEX snapshot access separately. An upgrade lists direct object grants
before removing legacy UPDATE on LOGGER_PREFS and DELETE on LOGGER_LOGS. Only an
upgrade from 3.x revokes DELETE, so you can grant it again afterwards, for example
for an archive job. `@logger_no_op.sql` leaves all grants unchanged.
It preserves existing read access and the configured PROTECT_ADMIN_PROCS
value. Review both before allowing package access. With FALSE, every package
consumer can administer levels, retention and purge operations. Only the
installation owner can select or disable the error plugin and run
`logger_configure` or `validate_logger`. Move these deployment steps into
an owner session before upgrading. Review any manually granted write
privileges separately. The installer preserves them except for the two
legacy grants listed above. Enable protection as the owner with

```sql
exec logger.set_pref('LOGGER','PROTECT_ADMIN_PROCS','TRUE');
commit;
```

You can lock the Logger schema after granting access. Logging and client
overrides continue to work. With `PROTECT_ADMIN_PROCS=TRUE`, changing the
global level or system preferences requires an owner session. With `FALSE`,
package consumers can still change them while the account is locked, except
for `PLUGIN_FN_ERROR`. Plan owner access for plugin selection, recompilation
and validation.

```sql
-- Run as SYSTEM
alter user <username> account lock;
```

To create synonyms, run this script as the consumer, who needs `CREATE SYNONYM`. Without a synonym, call the package
with its owner, for example `logger_user.logger.log('hello')`. Existing private synonyms must already point to the
same owner and object without a database link:
```sql
@scripts/create_logger_synonyms.sql <logger_owner>
```

## No-op option for production environments

Run `@logger_no_op.sql` as the owner to keep the Logger API available
without writing logs. For normal production use we recommend the regular
package with [level ERROR](logger-api.md#set_level) so errors remain visible.

The no-op **installer** still updates the shared tables, views and triggers.
When switching an existing installation, it applies the same checks and
rounding to legacy numeric preferences as a regular upgrade. For example,
`6,01` retention days become `7` and `.5` client expiry hours become `1`.
Zero, negative values and unreadable text such as `abc` stop the switch before object DDL.
Correct the named preference in the regular installation and retry.

The no-op installer leaves existing grants intact and compiles
`BIU_LOGGER_PREFS` with an empty body. The owner and anyone with INSERT
or UPDATE privileges can change preferences directly without the usual
checks. Review write grants before switching and keep the settings intact
until you reinstall the regular package.

Once installed, the no-op **package** ignores `set_pref` and returns NULL
from `get_pref`. Calling `set_level` raises ORA-20000. Inspect LOGGER_PREFS as the owner to see the stored values.
Run `@logger_install.sql` in a fresh owner session to resume logging with
the migrated settings. Both installers set PLSQL_CCFLAGS for their session, so
set your own flags again before compiling other code there.

Existing Scheduler jobs remain and keep reporting success, but the no-op
package neither purges rows nor removes expired client overrides. Disable
both [maintenance jobs](operations.md#maintenance) while no-op is installed, or plan the retention
of existing rows separately.

## Objects

The regular installer creates or upgrades the following objects.

| Type | Names |
| --- | --- |
| Packages and bodies | `LOGGER`, `LOGGER_BUFFER` (internal) |
| Procedures | `LOGGER_CONFIGURE`, `VALIDATE_LOGGER` |
| Tables | `LOGGER_LOGS`, `LOGGER_LOGS_APEX_ITEMS`, `LOGGER_PREFS`, `LOGGER_PREFS_BY_CLIENT_ID`, `LOGGER_SCOPE_LEVELS` |
| Triggers | `BIU_LOGGER_PREFS`, `BIU_LOGGER_APEX_ITEMS`, `AIUD_LOGGER_SCOPE_LEVELS` |
| Sequences | `LOGGER_LOGS_SEQ`, `LOGGER_APX_ITEMS_SEQ` |
| Views | `LOGGER_LOGS_5_MIN`, `LOGGER_LOGS_60_MIN`, `LOGGER_LOGS_TERSE` |
| Secondary indexes, created if missing | `LOGGER_LOGS_IDX1`, `LOGGER_LOGS_REF_ID_IDX`, `LOGGER_APEX_ITEMS_IDX1` |
| Optional Scheduler jobs | `LOGGER_PURGE_JOB`, `LOGGER_UNSET_PREFS_BY_CLIENT` with CREATE JOB |

Primary keys also have backing indexes. The no-op installer supplies
the package, tables, triggers and views. It does not provision the
regular configuration procedures, sequences, secondary indexes, jobs or
`AIUD_LOGGER_SCOPE_LEVELS`. Existing objects can remain after a switch.

## Uninstall

If applications still call Logger, first install the
[no-op build](#no-op-option-for-production-environments) in a new schema, grant
access to it and redirect callers before uninstalling the old Logger.
In each consumer schema, check the existing private synonyms and explicitly
replace those pointing to the old owner. For example, if the new owner is
`LOGGER_NOOP`, redirect the package with

```sql
create or replace synonym logger for logger_noop.logger;
```

The [synonym script](#restrict-access-grants--synonyms) refuses to switch
owners. Review table and view synonyms separately, including reader grants.
Change schema-qualified calls in application code and verify that callers
work with the new owner before removing the old installation.

Run the uninstall script as the installation owner.

```sql
@uninstall_logger.sql
```

The build generates a fixed drop list from its clean schema. Removal checks
for visible dependent foreign keys and drops the child table first, without
cascading into application constraints.

If a table is still in use, the script stops with ORA-00054. Run it again.

---

[← Documentation](README.md) · [Back to top](#installation-guide) · [Best practices →](best-practices.md)

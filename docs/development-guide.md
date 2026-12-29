[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Development guide

This document describes how to develop and build Logger.

## Developing

Change the files under `source/`, never those under `releases/`. The
[build](#building-logger) generates that folder.

### Conditional compilation

Logger uses [conditional compilation](https://docs.oracle.com/en/database/oracle/oracle-database/26/lnpls/conditional-compilation1.html) to switch features on and off. During installation `logger_configure` sets the
`plsql_ccflags`. To test other combinations without running it after each source
change, set the flags in your session.

```sql
alter session set plsql_ccflags = 'no_op:false, logger_debug:false, APEX:true, logger_plugin_error:false';
```

The flags currently used by Logger:

| Flag | Description |
| :--- | :--- |
| `$$no_op` | Selects the no-op body during generation in `source/install/gen_no_op.sql`. |
| `$$logger_no_op_install` | Set by the generated no-op installer. Skips regular preference seeding and trigger checks. |
| `$$logger_debug` | Enables `dbms_output` statements inside Logger itself for internal debugging. |
| `$$APEX` | Enables APEX-specific code paths (set when APEX is detected at install time). |
| `$$logger_plugin_error` | Enables the error plugin call path (set when `PLUGIN_FN_ERROR` is not `NONE`). |

### Tables

One script both installs and upgrades Logger, and it must be rerunnable at any
time. Check the current state before every table change. For example, add a column
only if it does not exist yet.

### $$logger_debug PLSQL_CCFLAG

Logger cannot log its own internals. Use `dbms_output.put_line` instead and wrap it
in the `logger_debug` flag.

```sql
...
$if $$logger_debug $then
  dbms_output.put_line('testing...');
$end
...
```

### $$no_op

The build preprocesses the package body with `NO_OP:TRUE`. The resulting
installer ships that body and uses `LOGGER_NO_OP_INSTALL:TRUE` for shared
installation scripts. The installer still performs DDL and migrates legacy
numeric preferences. Changing compilation flags later cannot restore code
removed during generation. Run the regular installer to resume logging.

In the installed no-op package, `ok_to_log` returns FALSE, logging functions
return NULL, `set_pref` does nothing and `set_level` raises ORA-20000.
Keep implementations needed by the debug specification in the generated
body. An existing `validate_logger` can expose them again on recompile.
Use a fresh owner session for recompilation and plan for ORA-04068 in
other active sessions. See [installation](installation.md).

Every new procedure or function must support the `no_op` flag. The existing ones
show the pattern.

The generated version of `logger_no_op.pkb` is written to the build's temporary
working directory, then assembled into `logger_no_op.sql` as part of the
release artifact. The source tree is not used for generated intermediates and
should remain free of build byproducts during and after the build.

## Integration tests

Use `tests/run-tests.sh --connect "$TEST_CONNECT"` for one empty schema.
The admin runner also covers direct upgrade from the local 3.1.1 fixture,
consumer privileges and preservation of the legacy context. See the [test guide](../tests/README.md).

| Test | What it verifies |
| :--- | :--- |
| Smoke test | Core log/purge/set_level cycle after install |
| Logic tests (`logger_test.sql`) | All public APIs, scope filters, timers, prefs, purge |
| Regression tests (`logger_regression_test.sql`) | Fixed bugs and application rules that are likely to regress |
| Consumer tests (`logger_consumer_test.sql`) | Non-admin access: log, ref_id, get_pref, ok_to_log, timers |
| Permissions tests (`logger_permissions_test.sql`) | Admin-protected procedures raise ORA-20000 for consumer schema |
| No-op tests (`logger_noop_test.sql`) | No-op build writes nothing, raises on set_level, returns null |
| Debug tests (`logger_debug_test.sql`) | Debug-only APIs: `assert`, `get_level_number`, `is_integer` |

```bash
cd tests
./run-tests.sh --admin-connect "sys/password@host/service as sysdba"
```

Before a release also run the [shell contracts](../tests/README.md#shell-contracts), `test-upgrade-compat.sh`, `test-install-guards.sh`,
`test-pref-migration.sh` and `test-optional-jobs.sh`. See the [test guide](../tests/README.md).

### Test placement standard

Every fixed bug and every durable application rule should get a test when it can realistically regress. Group new tests by behavior instead of by release date:

| File | Use for |
| --- | --- |
| `logger_test.sql` | Core owner-schema API behavior |
| `logger_regression_test.sql` | Historical bugfixes and explicit regression guards |
| `logger_consumer_test.sql` | Non-owner consumer behavior through grants and synonyms |
| `logger_permissions_test.sql` | Security and privilege boundaries |
| `logger_noop_test.sql` | No-op build behavior |
| `logger_debug_test.sql` | Debug conditional-compilation behavior |

If a change touches a shared rule and a consumer-visible path, add coverage in both relevant files.

### Performance tests

Use `tests/run-performance-tests.sh --connect "$TEST_CONNECT"` for concurrent
sessions on a disposable empty schema, or `--admin-connect "$ADMIN_CONNECT"`
for separate consumer schemas. The runner measures the current build and
validates persisted row counts, including suppressed calls.

### APEX tests

`tests/run-tests-fresh.sh --adb` runs the standard suite on ADB Free with
APEX installed. See the [container guide](container-tests.md).

Snapshot contents, exclusions and failure isolation need a live APEX session
and a prepared application. Run `test_apex_isolation.sql` and
`test_apex_secrets.sql` separately as described in the
[test guide](../tests/README.md#admin-integration-tests). The standard runner
does not provision that application.

### Known warning: PLS-00049 when upgrading from 3.1.1

When running the 3.1.1 upgrade path, the install script produces a warning during trigger creation:

```text
Warning: ORA-17110 / PLS-00049: bad bind variable 'NEW.PREF_TYPE'
```

Expect this only when the 3.1.1 installer first creates `biu_logger_prefs`. The trigger
references `:NEW.PREF_TYPE` before that installer adds the column and recompiles the
trigger. All objects must be valid and the trigger enabled before the upgrade starts.
See the [test guide](../tests/README.md).

### SQL client lifecycle

Source fragments and composable test scripts must not contain an unconditional
SQLcl/SQL*Plus `EXIT` or a `WHENEVER SQLERROR` directive. They may be included
in a larger SQL session and therefore do not own its error policy or lifecycle.

Scripts that users start directly set their own error policy. These are the
generated installers and uninstaller, `create_user.sql` and the grant and
synonym scripts. Some standalone test probes do the same.

The shell invocation boundary owns both concerns. Every SQL heredoc must set
`WHENEVER SQLERROR EXIT FAILURE` before including reusable scripts and must
issue `EXIT` as its final SQL client command. This keeps included scripts
composable while preserving fail-fast behavior for builds and tests.

## Building Logger

The build assembles and exercises both installers and the generated
uninstaller in a disposable Oracle schema. Each invocation has a unique
log under `build/logs/` or `BUILD_LOG_DIR`. The build waits for the SQL
client output to reach that file before scanning for Oracle and client
errors. An unreadable or empty log also blocks packaging.

The default ZIP destination is `releases/`. The archive contains the
installation scripts, package reference copies (including the generated
`logger_no_op.pkb`), VERSION, LICENSE, guides,
changelog and contributor notes. The test guide describes the source
checkout. Test runners and the legacy fixture stay in that checkout.
After extracting a ZIP, run `tests/check-release-docs.sh /path/to/extracted`
from the source checkout to check offline links.

Run `build/build.sh --connect "$BUILD_CONNECT"` from the repository root with
a dedicated empty schema. The script checks the schema before installing,
verifies object validity, generates uninstall and no-op scripts and exercises
both installations and their removal before emitting the artifact.

An optional container wrapper for developers without a running database is
documented separately in [`container-tests.md`](container-tests.md). It is a
local convenience and is not part of Logger's build requirements.

Builds default to the repository VERSION. Use `--version` to override it,
`--output-zip` to change the destination, or `--output-dir` to keep expanded files.

---

[← Documentation](README.md) · [Back to top](#development-guide) · [Optional container test workflows →](container-tests.md)

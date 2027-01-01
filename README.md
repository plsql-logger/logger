# ![PL/SQL Logger — Your transaction rolled back. Your logs didn't.](docs/assets/banner.svg)

**PL/SQL Logger** records errors, messages and timings in Oracle Database.
It writes in an autonomous transaction, so a rollback in your application
leaves successfully stored log entries available for investigation.

[Install](docs/installation.md) · [Upgrade](docs/upgrade.md) · [API reference](docs/logger-api.md) · [Operations](docs/operations.md) · [Documentation](docs/README.md)

## See what survives a rollback

Try this in SQL*Plus as the [Logger owner](docs/installation.md) after a fresh
installation. The demo catches a deliberate error so you can inspect the log.

```sql
variable log_id number

begin
  savepoint order_demo;
  raise_application_error(-20001, 'Out of stock');
exception
  when others then
    :log_id := logger.log_error('Order 4711 rejected', 'orders.submit');
    rollback to order_demo;
end;
/

select error_code, scope, text from logger_logs where id = :log_id;
```

| ERROR_CODE | SCOPE | TEXT |
| ---: | --- | --- |
| -20001 | orders.submit | Order 4711 rejected |

The error number is ready to group by. The stack is in `CALL_STACK`.
In application code, [re-raise the exception](docs/best-practices.md)
when the caller needs to handle it.

## Get started

Download `logger_27.1.1.zip` from [GitHub Releases](https://github.com/plsql-logger/logger/releases)
and unpack it. The source archives do not include the assembled installers.
See the [changelog](CHANGELOG.md) for release details.

**New installation.** Prepare a [new schema](docs/installation.md#install-into-a-new-schema)
or an [existing schema](docs/installation.md#install-into-an-existing-schema).
From the unpacked release directory, connect as the schema owner and run
`@logger_install.sql`. A fresh installation starts at `DEBUG`.
Applications can write with package `EXECUTE` alone.
[Reading the logs](docs/operations.md#read-the-logs) requires separate access.

**Updating from 27.1.0 or 27.1.1?** [Upgrade in place](docs/upgrade.md#updating-from-271x)
without converting logs. If you have ever disabled `PROTECT_ADMIN_PROCS`,
review the [administrative access fix](CHANGELOG.md#administrative-access)
before your next maintenance window.

**Coming from OraOpenSource Logger 3.1.1?** Check any alerts that parse
`TEXT` for Oracle errors. The fork stores the message, error number and
stack separately. New timestamps use UTC. Existing timestamps stay as
they are unless you migrate them.
[Compare the behavior](docs/why-upgrade.md) and [plan your upgrade](docs/upgrade.md).

## In production

| Task | Guide |
| --- | --- |
| Trace one client without raising the global log level | [Client settings](docs/logger-api.md#set_level) |
| Trace or quiet one module in all sessions | [Levels per scope](docs/logger-api.md#set_scope_level) |
| See what led up to an error | [Error history](docs/logger-api.md#automatic-error-history) · [Log buffer](docs/logger-api.md#log-buffer) |
| Measure a block of PL/SQL | [Timers](docs/logger-api.md#time_start) |
| Inspect recent errors and manage retention | [Operations](docs/operations.md) |
| Process a log entry with your own code | [Plugins](docs/plugins.md) |

## Database support

Start new projects on **Oracle AI Database 26ai (23.x)**.
Like its predecessor Oracle Database 23ai, it reports a 23.x version number.
Oracle Database 19c remains supported for existing applications.
On either platform, use the latest patches in development, test and
production. Support covers Release Updates published in the last twelve months.

See [tested versions and compatibility](docs/requirements.md#database-compatibility)
and [how to run the tests](tests/README.md).

## About this fork

Tyler Muth created Logger. Martin D'Souza, Alex Nuijten and other contributors
helped develop [OraOpenSource Logger](https://github.com/OraOpenSource/Logger).
This fork builds on their work and is based on OraOpenSource Logger 3.1.1.

We reviewed every issue that was open in the OraOpenSource repository at
the time of the fork.
The [changelog](CHANGELOG.md) covers what changed. The [decision history](docs/adr/history.md#reviewing-the-upstream-issues)
explains what we changed, what we kept and why.

Development takes place on [GitHub](https://github.com/plsql-logger/logger).
[Bug reports and pull requests](CONTRIBUTING.md) are welcome.
Logger is available under the [MIT license](LICENSE).

We use AI extensively in development and review.
[How we work](docs/ai-assisted-development.md) explains how we check changes
and which decisions the maintainer makes.

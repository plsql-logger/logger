# ![PL/SQL Logger documentation](assets/documentation.svg)

[Project home](../README.md) · [API reference](logger-api.md) · [Database support](requirements.md#database-compatibility) · [Changelog](../CHANGELOG.md)

## Get started

| I want to… | Start here |
| --- | --- |
| Install Logger for the first time | [New schema](installation.md#install-into-a-new-schema) · [Existing schema](installation.md#install-into-an-existing-schema) |
| Evaluate the fork for a 3.1.1 application | [Why upgrade?](why-upgrade.md) |
| Upgrade an existing installation | [Upgrade guide](upgrade.md) · [Optional UTC conversion](upgrade.md#utc-timestamps-and-optional-conversion) |
| Grant access or install the no-op package | [Installation guide](installation.md) |

## Write application code

[Best practices](best-practices.md) covers error handlers and reusable patterns.
Use the [API reference](logger-api.md) for signatures and examples.

- [Log an error](logger-api.md#log_error) · [Add parameters](logger-api.md#append_param) · [Measure elapsed time](logger-api.md#time_start)
- [Follow a request](logger-api.md#reference-id) · [Filter by scope](logger-api.md#scope-filters) · [Reset a pooled session](logger-api.md#session-reset)
- [Write a plugin](plugins.md) · [Explore community add-ons](addons.md)

## Run Logger

| Task | Guide |
| --- | --- |
| Investigate missing messages | [Read the logs](operations.md#read-the-logs) · [Logging diagnostics](logger-api.md#logging-diagnostics) |
| Trace one module | [Levels per scope](logger-api.md#set_scope_level) |
| See what led up to an error | [Error history](logger-api.md#automatic-error-history) · [Log buffer](logger-api.md#log-buffer) |
| Trace one client | [Set the level](logger-api.md#set_level) · [Configuration](operations.md#configuration) |
| Manage retention and storage | [Maintenance](operations.md#maintenance) · [Large values](operations.md#storage-of-large-values) |
| Move a schema | [Data Pump](operations.md#data-pump) · [Revalidate](operations.md#revalidating-an-installation) |

## Develop and contribute

**Workflow** · [Contributing](../CONTRIBUTING.md) · [Development guide](development-guide.md) · [Tests](../tests/README.md) · [Containers](container-tests.md)

**Design** · [Requirements](requirements.md) · [Architecture](architecture.md) · [Architectural decisions](adr/README.md)

**Project** · [Decision history](adr/history.md) · [AI-assisted development](ai-assisted-development.md) · [License](../LICENSE)

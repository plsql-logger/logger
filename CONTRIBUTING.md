[![](docs/assets/mini.svg) **PL/SQL Logger**](README.md) / [Documentation](docs/README.md)

# Contributing to Logger

Bug reports, focused improvements, documentation corrections, and pull
requests are welcome.

## Reporting issues and requesting features

For suspected vulnerabilities, [report privately on GitHub](https://github.com/plsql-logger/logger/security).
Keep security reports out of public issues and pull requests.

Before opening an issue, search the existing
[issues](https://github.com/plsql-logger/logger/issues) and
[pull requests](https://github.com/plsql-logger/logger/pulls).
Use the [issue templates](https://github.com/plsql-logger/logger/issues/new/choose)
and include enough context to make the report actionable:

- For a bug, describe the environment, steps to reproduce, expected behavior,
  actual behavior, and relevant error messages or minimal logs. Remove
  credentials, connection strings, personal data, and other secrets.
- For a feature request, describe the underlying use case and desired outcome,
  not only a proposed implementation. Include alternatives considered and the
  expected compatibility, operational, and performance impact where relevant.

Feature proposals should strengthen or simplify Logger's core purpose:
reliable PL/SQL logging, debugging, instrumentation, and timing. Improvements
to that core are welcome, including changes that make it safer, faster, easier
to operate, or easier to use. Logger should not become a general-purpose
framework or accumulate specialized features merely because they could be
implemented in the core. Functionality that can remain in an application,
plugin, or add-on without weakening the core should generally live there.

## Before making a change

- For substantial API, schema, compatibility, security, or architectural
  changes, discuss scope and trade-offs in an issue first. Use the private
  reporting channel above for suspected vulnerabilities.
- Keep changes focused. Separate unrelated cleanup from the behavior being
  proposed.

## Development workflow

Run `make help` from the repository root for [optional build and test
shortcuts](tests/README.md#make-shortcuts). Start with `make test-contracts`
to check the shell scripts without Oracle and `make lint-sql` for the
[PL/SQL lint](tests/README.md#plsql-lint).

1. Create a branch from the current default branch.
2. Change source files under `source/`; do not edit generated release artifacts.
3. Add focused regression coverage for changed behavior.
4. Update the relevant API, installation, architecture, or development
   documentation in the same change.
5. Add a concise entry under the unreleased version in the
   [changelog](CHANGELOG.md) for a user-visible change.
6. Run the checks appropriate to the change before opening a pull request.

Public pushes and pull requests to `main` run the
[shell contracts](tests/README.md#shell-contracts) and the PL/SQL lint,
then build and test on Oracle Free. Private repositories require a manual run, which uses
the owner's Actions allowance. See [CI coverage](tests/README.md#github-actions)
for what still needs separate verification.

The [development guide](docs/development-guide.md) explains conditional
compilation, upgrade-safe schema changes, build variants, and test placement.
The [test guide](tests/README.md) documents the integration, performance, and
existing-database workflows.

## Change expectations

- Preserve the public `LOGGER` package contract unless the proposed
  compatibility change is explicit and documented.
- Installation and schema changes must remain rerunnable for supported upgrade
  paths.
- Public API additions must also compile and behave safely in the no-op build.
- Reusable SQL scripts must not own the surrounding SQL client lifecycle or
  error policy.
- Follow the repository's `.editorconfig`: UTF-8, LF line endings, spaces, and
  a final newline.
- Never commit credentials, generated release artifacts, build logs, test logs,
  cached dependencies, or local tooling state.

## Documentation style

- One `#` title per file, then `##` sections. Use sentence case in headings.
- Tag every code fence with `sql`, `bash` or `text`.
- Start notes with `**Note:**`. The labels `**Writer**`, `**Reader**`, `**Owner**`
  and `**Plugin owner**` mark runnable examples for `tests/doc-examples.sh`.
- Use the terms no-op, client override, log entry and plugin consistently. Use exact names for code
  objects, such as `logger_no_op.sql`.
- State how evidence was obtained: automated or manual, version and client.
- Each topic has one ADR that states what applies now. Edit it when the decision
  changes. Do not rewrite ADRs or the decision history only to match a new style.

## Pull requests

A pull request should explain the reason for the change, its compatibility or
operational impact, and the verification actually performed. Link the relevant
issue when one exists. If a check could not be run, state the limitation rather
than marking it as successful.

By contributing, you agree that your contribution is provided under the
project's [MIT license](LICENSE).

---

[← Documentation](docs/README.md) · [Back to top](#contributing-to-logger)

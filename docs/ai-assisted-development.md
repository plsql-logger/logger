[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# AI-assisted development

We use AI extensively to develop, test, review and document Logger.
**The maintainer is responsible for the software and decides when to release it.**

## Why we use AI

A small change to Logger can affect applications that have used the same
PL/SQL calls for years. AI agents help us trace those effects across the
package, installation scripts and documentation. They also help us explore
cases that are easy to overlook, such as a session changing its language
settings between two logging calls.

## How we check changes

We separate implementation from review. Reviewers start in fresh sessions
without the implementing agent’s reasoning. They examine the code from
different angles, including API compatibility, upgrade safety and performance.

We check findings against the source and try to reproduce them on Oracle
Database. For a confirmed bug, we first write a regression test that exposes
the failure. We then apply the fix and run the test again.

Before release, we run the [test matrix](../tests/README.md) against the
revision used to build the release archive. This includes upgrades from
OraOpenSource Logger 3.1.1.

## What the maintainer decides

The maintainer sets priorities, resolves architectural trade-offs and decides
which changes to existing behavior are acceptable. The
[decision history](adr/history.md) explains those choices and their
implications for users upgrading from 3.1.1.

## Where checks can fall short

An agent can confidently misread Oracle documentation or describe a failure
that the schema’s constraints make impossible. Independent reviewers can
share the same mistaken assumption. Even a passing test can miss a problem
if it runs only with default session settings.

## How you can help

If Logger behaves unexpectedly, a small reproducible example is especially
useful. Include your database version and Release Update, relevant session
settings, and what you expected to happen. Remove credentials and sensitive
data before sharing. The [contribution guide](../CONTRIBUTING.md) explains
how to report issues and propose changes.

---

[← Documentation](README.md) · [Back to top](#ai-assisted-development)

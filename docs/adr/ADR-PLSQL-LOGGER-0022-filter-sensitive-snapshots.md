[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0022: Filter sensitive snapshots before persistence

Status: accepted

## Context

APEX passwords have a specific page item type. Application items lack that
type and a normal text field can carry a credential. A name such as P1_KEY
may equally denote a harmless record identifier.

## Options considered

- Exclude only password items.
- Guess sensitivity from item names.
- Limit capture to known control types and let applications exclude more items.

## Decision

Restrict page snapshots to known, unrestricted and unencrypted native input
controls, including all selection controls. Restrict application snapshots to metadata protection code N.
Omit other classes even when null values are requested. Allow applications
to exclude additional names per session. Skip common cookie, authorization
and API credential CGI variables. Provide a parameter marker that requires
only a label, keeping the value out of both the log and the plugin record.

## Rationale

Password types cannot identify secrets in application items or ordinary
text fields. A name filter can miss a credential and suppress an unrelated
record key. Metadata narrows the default capture while the application
supplies the business knowledge needed for additional exclusions.

## Consequences

- Unfamiliar controls and older or localized metadata can leave safe items
  out of a snapshot. Session-state protection governs how a value is set
  and cannot establish whether it is safe to log.
- Applications must exclude business secrets, including unrestricted
  application items. Reapply exclusions after `reset_session`.
- Operators must review historical rows, grants and exported data separately.
  Raw messages, extras, query strings and arbitrary headers can still contain secrets.

## Verification

- [Sensitive inputs](../logger-api.md#sensitive-inputs) and
  [APEX snapshots](../logger-api.md#log_apex_items).
- `tests/sql/logger/test_apex_secrets.sql` checks item selection and exclusions
  in an APEX session. `tests/sql/logger/test_session.sql` checks the parameter
  marker and CGI filtering.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0022-filter-sensitive-snapshots-before-persistence)

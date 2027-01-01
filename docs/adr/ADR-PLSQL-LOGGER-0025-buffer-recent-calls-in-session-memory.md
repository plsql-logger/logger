[![](../assets/mini.svg) **PL/SQL Logger**](../../README.md) / [Documentation](../README.md) / [Decisions](README.md)

# ADR-PLSQL-LOGGER-0025: Buffer recent calls in session memory

Status: accepted

## Context

Production usually runs at ERROR. When an error occurs, the DEBUG and
INFORMATION calls that led to it are gone. Patrick Barel proposed keeping
suppressed calls in memory and writing them when an error is logged.

## Options considered

- Buffer every suppressed call in all sessions and write the rows on error.
- Let the application start the buffer and read the history as text.
- Keep the buffer inside LOGGER or in a package of its own.

## Decision

Both modes record `log`, `log_information`, `log_warning` and `log_error`.

- Session filters and a level of OFF prevent capture. Drop the oldest entries first.
- Limit the buffer by the number of entries only, at most 1000. Each field has its own limit,
  so the size of an entry is bounded too.
- Hold the entries in the internal package LOGGER_BUFFER. LOGGER keeps the
  active flag, so calls without a buffer never touch that package.
- A capture failure never costs a log entry.
- `reset_session` discards the history.

**Explicit buffer, controlled by the application**

- `begin_buffer` starts capture and `end_buffer` ends it. The application reads the history
  with `buffer_snapshot` and stores it where it wants, for example in `p_extra`.
- Include calls that Logger stores anyway. Keep text, and with PARAMS up to four parameters.
- After a failure, snapshots name the error.

**Automatic history, controlled by the administrator**

- `ERROR_HISTORY` switches it on for all sessions. It is off by default.
- Keep only suppressed calls and write them as rows after the next stored error.
- Another client identifier, an active client override and `begin_buffer` discard it.
- Keep a copy of the size on the LEVEL row, which every call reads anyway.
- Write the entries one at a time. A copy of the history doubled or tripled its memory.

## Rationale

Capture costs several times a suppressed call, so sessions opt in. Explicit
start and reset keep pooled requests apart. Text in the error row stays with
that error and needs no further rows, retention rules or grants.

Patrick Barel reported from production that the history helps most when the
application needs no change, and that individual rows are easier to search than one
CLOB. The automatic history therefore writes rows. It stays optional because of its cost
and the additional rows. Storing the error first keeps it safe if the history fails.

A configured size of 100 should keep 100 entries. An additional limit of 64 KiB kept only
64 with texts of 1024 bytes, and 23 with every field at its limit. Without it, capture needs no byte
accounting and no repair after an aborted call.

## Consequences

- The administrator is responsible for the memory, entries multiplied by sessions. We measured
  82 KB for 100 typical entries and 3.3 MB for 1000 at their limits.
- The history is lost when the session ends or LOGGER_BUFFER is recompiled.
- Explicit buffer: The application must be changed. Stored with an error, DEBUG text follows
  the retention of that error, while the default purge removes DEBUG rows. An error
  plugin receives it as part of EXTRA and can pass it on.
- Explicit buffer: Any code in the same session with EXECUTE on LOGGER can read the history
  without a grant on the log tables. [ADR-0021](ADR-PLSQL-LOGGER-0021-bound-client-overrides.md)
  separates these rights for stored rows only. Other sessions have no access.
- Automatic history: The rows have higher IDs than their error and follow the retention of
  their own level. Plugins do not receive them, and `buffer_snapshot` does not return them.
- Automatic history: In a pool, only `reset_session` or another client identifier separates requests.

## Verification

- [Log buffer](../logger-api.md#log-buffer).
- `tests/sql/logger/test_buffer.sql` covers content, limits, filters and reset.
  `tests/sql/logger/test_buffer_failure.sql` covers a broken or recompiled
  LOGGER_BUFFER.
- `tests/sql/logger/test_error_history.sql` covers the automatic history, including
  request boundaries and a failed write.

---

[← Documentation](../README.md) · [Back to top](#adr-plsql-logger-0025-buffer-recent-calls-in-session-memory)

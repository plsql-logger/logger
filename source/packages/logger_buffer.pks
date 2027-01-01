create or replace package logger_buffer
  authid definer
  accessible by (package logger)
as
  -- Session-local history of recent log calls. Internal to LOGGER, which
  -- owns the public API and decides which calls are captured.
  -- Uses no LOGGER types or constants, so LOGGER can compile after it.

  gc_max_text_bytes constant pls_integer := 1024;
  gc_max_params_bytes constant pls_integer := 512;

  -- PL/SQL reserves the full length of variables declared below 4000 bytes.
  -- The larger declarations allocate only what an entry needs.
  type rec_entry is record(
    time_stamp timestamp,
    level_number number,
    level_name varchar2(30),
    scope varchar2(32767),
    ref_id varchar2(32767),
    text varchar2(32767),
    params varchar2(32767),
    truncated boolean);

  procedure start_capture(
    p_detail in varchar2,
    p_max_entries in pls_integer);

  procedure capture(
    p_level_number in number,
    p_level_name in varchar2,
    p_scope in varchar2,
    p_text in varchar2,
    p_params in varchar2,
    p_params_truncated in boolean,
    p_ref_id in varchar2);

  procedure stop_capture;

  -- Changes the limit of a running capture and keeps the newest entries.
  procedure resize(p_max_entries in pls_integer);

  function entry_count return pls_integer;

  -- Returns the oldest entry and removes it. One at a time, because a copy of
  -- the whole history can take several megabytes.
  procedure take_entry(p_entry out nocopy rec_entry);

  -- Does not change the history. NULL if nothing was captured.
  function snapshot return clob;
end logger_buffer;
/

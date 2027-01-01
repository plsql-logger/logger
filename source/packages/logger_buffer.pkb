create or replace package body logger_buffer
as
  gc_max_scope_bytes constant pls_integer := 1000;
  gc_max_ref_id_bytes constant pls_integer := 255;
  gc_max_sequence constant pls_integer := 2147483647;
  gc_line_feed constant varchar2(1) := chr(10);

  -- Indexed by the sequence number of the entry.
  type tab_entry is table of rec_entry index by pls_integer;
  g_entries tab_entry;
  g_detail varchar2(30);
  g_max_entries pls_integer;
  g_sequence pls_integer := 0;
  -- Calls before the last renumbering.
  g_offset number := 0;
  g_dropped pls_integer := 0;

  procedure clear is
  begin
    g_entries.delete;
    g_detail := null;
    g_sequence := 0;
    g_offset := 0;
    g_dropped := 0;
  end clear;

  procedure start_capture(
    p_detail in varchar2,
    p_max_entries in pls_integer)
  is
  begin
    clear;
    g_max_entries := p_max_entries;
    g_detail := p_detail;
  end start_capture;

  procedure stop_capture is
  begin
    clear;
  end stop_capture;

  procedure evict(p_max_entries in pls_integer) is
  begin
    while g_entries.count > p_max_entries loop
      g_entries.delete(g_entries.first);
    end loop;
  end evict;

  procedure resize(p_max_entries in pls_integer) is
  begin
    g_max_entries := p_max_entries;
    evict(p_max_entries);
  end resize;

  -- A long session can use up the index range. Start again at 1.
  procedure renumber is
    l_old pls_integer := g_entries.first;
    l_new pls_integer := 0;
  begin
    while l_old is not null loop
      l_new := l_new + 1;
      if l_old <> l_new then
        g_entries(l_new) := g_entries(l_old);
        g_entries.delete(l_old);
      end if;
      l_old := g_entries.next(l_new);
    end loop;
    g_offset := g_offset + g_sequence - l_new;
    g_sequence := l_new;
  end renumber;

  procedure capture(
    p_level_number in number,
    p_level_name in varchar2,
    p_scope in varchar2,
    p_text in varchar2,
    p_params in varchar2,
    p_params_truncated in boolean,
    p_ref_id in varchar2)
  is
    l_entry rec_entry;
  begin
    if g_detail is null or (p_text is null and p_params is null) then
      return;
    end if;

    -- LOGGER_LOGS cannot store these values either.
    if lengthb(p_scope) > gc_max_scope_bytes or lengthb(p_ref_id) > gc_max_ref_id_bytes then
      g_dropped := g_dropped + 1;
      return;
    end if;

    l_entry.time_stamp := sys_extract_utc(systimestamp);
    l_entry.level_number := p_level_number;
    l_entry.level_name := p_level_name;
    l_entry.scope := lower(p_scope);
    l_entry.ref_id := p_ref_id;
    l_entry.truncated := p_params_truncated;
    if lengthb(p_text) > gc_max_text_bytes then
      l_entry.text := substrb(p_text, 1, gc_max_text_bytes);
      l_entry.truncated := true;
    else
      l_entry.text := p_text;
    end if;
    if lengthb(p_params) > gc_max_params_bytes then
      l_entry.params := substrb(p_params, 1, gc_max_params_bytes);
      l_entry.truncated := true;
    else
      l_entry.params := p_params;
    end if;

    evict(g_max_entries - 1);
    if g_sequence = gc_max_sequence then
      renumber;
    end if;
    g_sequence := g_sequence + 1;
    g_entries(g_sequence) := l_entry;
  exception
    when others then
      g_dropped := g_dropped + 1;
  end capture;

  function entry_count return pls_integer is
  begin
    return g_entries.count;
  end entry_count;

  procedure take_entry(p_entry out nocopy rec_entry) is
  begin
    p_entry := g_entries(g_entries.first);
    g_entries.delete(g_entries.first);
  end take_entry;

  function snapshot return clob is
    l_result clob;
    l_buffer varchar2(32767);
    l_index pls_integer;
    l_truncated pls_integer := 0;

    procedure append(p_value in varchar2) is
    begin
      if nvl(lengthb(l_buffer), 0) + lengthb(p_value) > 32767 then
        l_result := l_result || l_buffer;
        l_buffer := null;
      end if;
      l_buffer := l_buffer || p_value;
    end append;

    -- Indentation keeps line breaks in a value from imitating a new entry.
    procedure append_block(p_value in varchar2) is
    begin
      if p_value is not null then
        append('  ' || replace(replace(replace(p_value, chr(13) || gc_line_feed, gc_line_feed),
          chr(13), gc_line_feed), gc_line_feed, gc_line_feed || '  ') || gc_line_feed);
      end if;
    end append_block;

    function one_line(p_value in varchar2) return varchar2 is
    begin
      return translate(p_value, chr(13) || gc_line_feed, '  ');
    end one_line;
  begin
    if g_entries.count = 0 and g_dropped = 0 then
      return null;
    end if;

    l_index := g_entries.first;
    while l_index is not null loop
      if g_entries(l_index).truncated then
        l_truncated := l_truncated + 1;
      end if;
      l_index := g_entries.next(l_index);
    end loop;

    append('*** Buffered log history ***' || gc_line_feed
      || 'Detail: ' || g_detail
      || ' | Entries: ' || g_entries.count
      || ' | Evicted: ' || (g_offset + g_sequence - g_entries.count)
      || ' | Truncated: ' || l_truncated
      || ' | Dropped: ' || g_dropped || gc_line_feed);

    l_index := g_entries.first;
    while l_index is not null loop
      append(gc_line_feed || '#' || (g_offset + l_index) || ' '
        || to_char(g_entries(l_index).time_stamp, 'yyyy-mm-dd"T"hh24:mi:ss.ff6"Z"', 'nls_calendar=gregorian')
        || ' ' || rpad(g_entries(l_index).level_name, 11)
        || ' ' || nvl(one_line(g_entries(l_index).scope), '-')
        || case when g_entries(l_index).ref_id is not null then
             ' ref_id=' || one_line(g_entries(l_index).ref_id) end
        || case when g_entries(l_index).truncated then ' [truncated]' end
        || gc_line_feed);
      append_block(g_entries(l_index).text);
      append_block(g_entries(l_index).params);
      l_index := g_entries.next(l_index);
    end loop;

    append(gc_line_feed || '*** End buffered log history ***');
    l_result := l_result || l_buffer;
    return l_result;
  end snapshot;
end logger_buffer;
/

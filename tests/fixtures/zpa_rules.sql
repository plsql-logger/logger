-- One error for each enabled rule of zpa-rules.json. Never install this file.
create or replace package body zpa_rules is
  function function_without_return(p_id number) return number is
  begin
    if p_id is null then
      null;
    end if;
  end;

  procedure rules(p_id number) is
    l_count number;
    l_date date;
    l_unused number;
    cursor c_unused is select dummy from dual;
  begin
    if p_id = null then
      l_count := 1;
    end if;
    select count(*) into l_count from dual where dummy not in ('X', null);
    if p_id = 1 then
      l_count := 1;
    elsif p_id = 1 then
      l_count := 2;
    end if;
    if p_id = 2 then
      l_count := 3;
    else
      l_count := 3;
    end if;
    l_date := to_date('2027-01-01');
    return;
    l_count := 4;
  end;
end;
/
create or replace procedure parsing_error is
begin
  if then
end;
/

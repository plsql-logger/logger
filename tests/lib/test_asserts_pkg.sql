-- Shared assertion helpers for the hand-rolled SQL*Plus test scripts under
-- tests/*.sql. Created once at the top of each script (a plain, top-level
-- '@' include, never nested inside an open PL/SQL block — SQLcl's script
-- parser loses track of an open 'declare' section when a file inclusion
-- happens mid-block, see tests/sqlplus-lib-contract-test.sh). Callers must
-- invoke test_asserts.reset before their first check, since package state
-- persists for the lifetime of the session, not just one anonymous block.
--
-- unique_scope, setup, and skip_test stay local to each caller: their
-- bodies differ per test file (or, in logger_regression_test.sql, per
-- anonymous block within the same file) in ways that matter for the test,
-- not just incidentally.

create or replace package test_asserts as

  procedure reset;

  procedure pass(p_test in varchar2);
  procedure fail(p_test in varchar2, p_detail in varchar2 default null);
  procedure check_true(p_test in varchar2, p_cond in boolean, p_detail in varchar2 default null);
  procedure check_eq(p_test in varchar2, p_actual in varchar2, p_expected in varchar2);
  procedure check_null(p_test in varchar2, p_val in varchar2);
  procedure check_not_null(p_test in varchar2, p_val in varchar2);
  procedure section(p_name in varchar2);

  function pass_count return pls_integer;
  function fail_count return pls_integer;

  function log_count(p_scope in varchar2, p_text_like in varchar2 default null) return pls_integer;
  function last_row(p_scope in varchar2) return logger_logs%rowtype;

end test_asserts;
/

create or replace package body test_asserts as

  g_pass pls_integer := 0;
  g_fail pls_integer := 0;

  procedure reset is
  begin
    g_pass := 0;
    g_fail := 0;
  end reset;

  procedure pass(p_test in varchar2) is
  begin
    g_pass := g_pass + 1;
    dbms_output.put_line('  PASS: ' || p_test);
  end pass;

  procedure fail(p_test in varchar2, p_detail in varchar2 default null) is
  begin
    g_fail := g_fail + 1;
    dbms_output.put_line('  FAIL: ' || p_test ||
      case when p_detail is not null then ' -- ' || p_detail end);
  end fail;

  procedure check_true(p_test in varchar2, p_cond in boolean, p_detail in varchar2 default null) is
  begin
    if p_cond then pass(p_test); else fail(p_test, p_detail); end if;
  end check_true;

  procedure check_eq(p_test in varchar2, p_actual in varchar2, p_expected in varchar2) is
  begin
    if nvl(p_actual,'<null>') = nvl(p_expected,'<null>') then
      pass(p_test);
    else
      fail(p_test, 'expected=[' || p_expected || '] actual=[' || p_actual || ']');
    end if;
  end check_eq;

  procedure check_null(p_test in varchar2, p_val in varchar2) is
  begin
    if p_val is null then pass(p_test); else fail(p_test, 'expected null, got [' || p_val || ']'); end if;
  end check_null;

  procedure check_not_null(p_test in varchar2, p_val in varchar2) is
  begin
    if p_val is not null then pass(p_test); else fail(p_test, 'expected non-null'); end if;
  end check_not_null;

  procedure section(p_name in varchar2) is
  begin
    dbms_output.put_line('');
    dbms_output.put_line('-- ' || p_name || ' --');
  end section;

  function pass_count return pls_integer is
  begin
    return g_pass;
  end pass_count;

  function fail_count return pls_integer is
  begin
    return g_fail;
  end fail_count;

  function log_count(p_scope in varchar2, p_text_like in varchar2 default null) return pls_integer is
    l_count pls_integer;
  begin
    select count(1)
      into l_count
      from logger_logs
     where scope = p_scope
       and (p_text_like is null or text like p_text_like);

    return l_count;
  end log_count;

  function last_row(p_scope in varchar2) return logger_logs%rowtype is
    l_row logger_logs%rowtype;
  begin
    select * into l_row from logger_logs where scope = p_scope order by id desc fetch first 1 rows only;
    return l_row;
  exception
    when no_data_found then return l_row;
  end last_row;

end test_asserts;
/

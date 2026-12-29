-- drop_user.sql — Drop user if exists
--
-- Parameters:
--   &1  username
--
-- Usage:
--   @drop_user.sql MYUSER
--

set serveroutput on size unlimited
set verify off

DECLARE
  l_count pls_integer;
  l_session_user VARCHAR2(30) := UPPER(SYS_CONTEXT('USERENV', 'SESSION_USER'));
BEGIN
  DBMS_OUTPUT.PUT_LINE('Drop helper target=' || UPPER('&1') || ' session_user=' || l_session_user);
  SELECT COUNT(*)
    INTO l_count
    FROM v$session
   WHERE username = UPPER('&1');

  IF l_count > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'Cannot drop connected user &1');
  ELSE
    SELECT COUNT(*) INTO l_count FROM dba_users WHERE username = UPPER('&1');
    IF l_count > 0 THEN
      EXECUTE IMMEDIATE 'DROP USER &1 CASCADE';
      DBMS_OUTPUT.PUT_LINE('Dropped existing user &1');
    END IF;
  END IF;
END;
/

-- Validate that the effective Logger test admin has the exact privilege class
-- required by the provisioning harness.
--
-- This is intentionally run after the optional SYSDBA bootstrap to verify that
-- the derived <PREFIX>_ADMIN user is actually sufficient for the job.

set serveroutput on size unlimited
set feedback off
set verify off

DECLARE
  l_session_user VARCHAR2(128);
  l_is_sysdba VARCHAR2(5) := 'FALSE';
  l_missing_count NUMBER := 0;

  TYPE t_privs IS TABLE OF VARCHAR2(128);
  l_required_privs t_privs := t_privs(
    'CREATE USER',
    'DROP USER',
    'ALTER USER',
    'CREATE TABLESPACE',
    'DROP TABLESPACE',
    'GRANT ANY OBJECT PRIVILEGE',
    'SELECT ANY DICTIONARY'
  );

  -- Mirrors source/install/create_user.sql's own grant list: what this
  -- preflight actually needs to guarantee is that the admin can grant these
  -- specific system privileges to test users, not that it holds the sweeping
  -- GRANT ANY PRIVILEGE. Autonomous Database's ADMIN user is the case that
  -- forced the distinction: it holds each of these WITH ADMIN OPTION
  -- individually as part of its curated role set, but does not expose GRANT
  -- ANY PRIVILEGE at all (verified against a live Oracle ADB Free instance).
  TYPE t_grantable_privs IS TABLE OF VARCHAR2(128);
  l_grantable_privs t_grantable_privs := t_grantable_privs(
    'CREATE SESSION',
    'CREATE VIEW',
    'CREATE JOB',
    'CREATE TABLE',
    'CREATE SEQUENCE',
    'CREATE TRIGGER',
    'CREATE PROCEDURE'
  );

  FUNCTION has_role_or_priv(p_name IN VARCHAR2) RETURN BOOLEAN IS
    l_count NUMBER;
  BEGIN
    SELECT COUNT(*)
    INTO l_count
    FROM (
      SELECT privilege AS name FROM session_privs
      UNION ALL
      SELECT role AS name FROM session_roles
    )
    WHERE name = p_name;

    RETURN l_count > 0;
  END has_role_or_priv;

  FUNCTION has_admin_option(p_priv IN VARCHAR2) RETURN BOOLEAN IS
    l_count NUMBER;
  BEGIN
    SELECT COUNT(*)
    INTO l_count
    FROM user_sys_privs
    WHERE privilege = p_priv
      AND admin_option = 'YES';

    RETURN l_count > 0;
  END has_admin_option;

  FUNCTION can_grant_test_user_privs RETURN BOOLEAN IS
  BEGIN
    IF has_role_or_priv('GRANT ANY PRIVILEGE') THEN
      RETURN TRUE;
    END IF;

    FOR i IN 1 .. l_grantable_privs.COUNT LOOP
      IF NOT has_admin_option(l_grantable_privs(i)) THEN
        RETURN FALSE;
      END IF;
    END LOOP;

    RETURN TRUE;
  END can_grant_test_user_privs;

  FUNCTION can_select(p_sql IN VARCHAR2) RETURN BOOLEAN IS
    l_value NUMBER;
  BEGIN
    EXECUTE IMMEDIATE p_sql INTO l_value;
    RETURN TRUE;
  EXCEPTION
    WHEN OTHERS THEN
      RETURN FALSE;
  END can_select;
BEGIN
  SELECT SYS_CONTEXT('USERENV', 'SESSION_USER')
  INTO l_session_user
  FROM dual;

  BEGIN
    SELECT SYS_CONTEXT('USERENV', 'ISDBA')
    INTO l_is_sysdba
    FROM dual;
  EXCEPTION
    WHEN OTHERS THEN
      l_is_sysdba := 'FALSE';
  END;

  DBMS_OUTPUT.PUT_LINE('Logger test admin preflight for user ' || l_session_user);
  DBMS_OUTPUT.PUT_LINE('ISDBA=' || l_is_sysdba);

  IF l_is_sysdba = 'TRUE' THEN
    DBMS_OUTPUT.PUT_LINE('OK  SYSDBA session detected, provisioning privileges assumed.');
    RETURN;
  END IF;

  FOR i IN 1 .. l_required_privs.COUNT LOOP
    IF has_role_or_priv(l_required_privs(i)) THEN
      DBMS_OUTPUT.PUT_LINE('OK  privilege ' || l_required_privs(i));
    ELSE
      DBMS_OUTPUT.PUT_LINE('ERR missing privilege ' || l_required_privs(i));
      l_missing_count := l_missing_count + 1;
    END IF;
  END LOOP;

  IF can_grant_test_user_privs THEN
    DBMS_OUTPUT.PUT_LINE('OK  can grant the required system privileges to test users');
  ELSE
    DBMS_OUTPUT.PUT_LINE('ERR cannot grant the required system privileges to test users (needs GRANT ANY PRIVILEGE, or ADMIN OPTION on each of: '
      || 'CREATE SESSION, CREATE VIEW, CREATE JOB, CREATE TABLE, CREATE SEQUENCE, CREATE TRIGGER, CREATE PROCEDURE)');
    l_missing_count := l_missing_count + 1;
  END IF;

  IF has_role_or_priv('SELECT_CATALOG_ROLE')
     OR can_select('SELECT 1 FROM DBA_USERS WHERE ROWNUM = 1')
  THEN
    DBMS_OUTPUT.PUT_LINE('OK  catalog access for DBA_* views');
  ELSE
    DBMS_OUTPUT.PUT_LINE('ERR missing catalog access for DBA_* views');
    l_missing_count := l_missing_count + 1;
  END IF;

  IF has_role_or_priv('SELECT_CATALOG_ROLE')
     OR can_select('SELECT 1 FROM V$PARAMETER WHERE ROWNUM = 1')
  THEN
    DBMS_OUTPUT.PUT_LINE('OK  access to V$PARAMETER');
  ELSE
    DBMS_OUTPUT.PUT_LINE('ERR missing access to V$PARAMETER');
    l_missing_count := l_missing_count + 1;
  END IF;

  IF l_missing_count > 0 THEN
    RAISE_APPLICATION_ERROR(-20020, 'Logger test admin preflight failed, missing privileges: ' || l_missing_count);
  END IF;
END;
/

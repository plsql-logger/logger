-- Drop the prefixed users and tablespaces belonging to a reusable Logger test
-- environment.
--
-- Missing objects are reported but not treated as an error so cleanup can be
-- rerun safely after partial or interrupted test runs.

set serveroutput on size unlimited
set feedback off
set verify off

define cleanup_data_tablespace = "&1"
define cleanup_temp_tablespace = "&2"
define cleanup_tablespace_mode = "&3"
define cleanup_admin_user = "&4"
define cleanup_build_user = "&5"
define cleanup_a_user = "&6"
define cleanup_b_user = "&7"
-- Older manifests include a third owner. New runs pass a dash.
define cleanup_nc_user = "&8"
define cleanup_a_demo_user = "&9"
define cleanup_a_demo_old_user = "&10"
define cleanup_b_demo_user = "&11"
define cleanup_b_demo_old_user = "&12"

DECLARE
  TYPE t_names IS TABLE OF VARCHAR2(30);

  l_data_tablespace VARCHAR2(30) := UPPER('&cleanup_data_tablespace');
  l_temp_tablespace VARCHAR2(30) := UPPER('&cleanup_temp_tablespace');
  l_tablespace_mode VARCHAR2(30) := UPPER('&cleanup_tablespace_mode');
  l_session_user VARCHAR2(30) := SYS_CONTEXT('USERENV', 'SESSION_USER');
  l_users t_names := t_names(
    NULLIF(UPPER('&cleanup_admin_user'), '-'), NULLIF(UPPER('&cleanup_build_user'), '-'),
    NULLIF(UPPER('&cleanup_a_user'), '-'), NULLIF(UPPER('&cleanup_b_user'), '-'),
    NULLIF(UPPER('&cleanup_nc_user'), '-'), NULLIF(UPPER('&cleanup_a_demo_user'), '-'),
    NULLIF(UPPER('&cleanup_a_demo_old_user'), '-'), NULLIF(UPPER('&cleanup_b_demo_user'), '-'),
    NULLIF(UPPER('&cleanup_b_demo_old_user'), '-')
  );
BEGIN
  FOR i IN 1 .. l_users.COUNT LOOP
    IF l_users(i) IS NOT NULL AND l_users(i) != l_session_user THEN
      BEGIN
        EXECUTE IMMEDIATE 'DROP USER ' || l_users(i) || ' CASCADE';
        DBMS_OUTPUT.PUT_LINE('Dropped user ' || l_users(i));
      EXCEPTION
        WHEN OTHERS THEN
          IF SQLCODE = -1918 THEN
            DBMS_OUTPUT.PUT_LINE('User ' || l_users(i) || ' does not exist');
          ELSE
            RAISE;
        END IF;
      END;
    ELSIF l_users(i) = l_session_user THEN
      DBMS_OUTPUT.PUT_LINE('Skipping connected user ' || l_users(i));
    END IF;
  END LOOP;

  IF l_tablespace_mode != 'SHARED' THEN
    BEGIN
      EXECUTE IMMEDIATE 'DROP TABLESPACE ' || l_data_tablespace || ' INCLUDING CONTENTS AND DATAFILES';
      DBMS_OUTPUT.PUT_LINE('Dropped tablespace ' || l_data_tablespace);
    EXCEPTION
      WHEN OTHERS THEN
        IF SQLCODE = -959 THEN
          DBMS_OUTPUT.PUT_LINE('Tablespace ' || l_data_tablespace || ' does not exist');
        ELSE
          RAISE;
        END IF;
    END;

    BEGIN
      EXECUTE IMMEDIATE 'DROP TABLESPACE ' || l_temp_tablespace || ' INCLUDING CONTENTS AND DATAFILES';
      DBMS_OUTPUT.PUT_LINE('Dropped temporary tablespace ' || l_temp_tablespace);
    EXCEPTION
      WHEN OTHERS THEN
        IF SQLCODE = -959 THEN
          DBMS_OUTPUT.PUT_LINE('Temporary tablespace ' || l_temp_tablespace || ' does not exist');
        ELSE
          RAISE;
        END IF;
    END;
  ELSE
    DBMS_OUTPUT.PUT_LINE('Shared tablespaces reused; not dropping tablespaces.');
  END IF;
END;
/

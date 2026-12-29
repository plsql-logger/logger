-- Create a temporary prefixed admin user for the Logger test harness.
--
-- This script is intentionally called only from a SYSDBA bootstrap session.
-- The resulting admin user is then used for all further provisioning so the
-- harness does not continue to run as SYS.

set serveroutput on size unlimited
set feedback off
set verify off

define admin_user = "&1"
define admin_password = "&2"

DECLARE
  l_admin_user VARCHAR2(30) := UPPER('&admin_user');
  l_admin_password VARCHAR2(255) := '&admin_password';
  l_default_tablespace VARCHAR2(30);
  l_temp_tablespace VARCHAR2(30);

  TYPE t_privs IS TABLE OF VARCHAR2(128);
  l_privs t_privs := t_privs(
    'CREATE SESSION',
    'CREATE USER',
    'DROP USER',
    'ALTER USER',
    'CREATE TABLESPACE',
    'DROP TABLESPACE',
    'GRANT ANY PRIVILEGE',
    'GRANT ANY OBJECT PRIVILEGE',
    'SELECT ANY DICTIONARY'
  );
BEGIN
  SELECT property_value
  INTO l_default_tablespace
  FROM database_properties
  WHERE property_name = 'DEFAULT_PERMANENT_TABLESPACE';

  SELECT property_value
  INTO l_temp_tablespace
  FROM database_properties
  WHERE property_name = 'DEFAULT_TEMP_TABLESPACE';

  EXECUTE IMMEDIATE
    'CREATE USER ' || l_admin_user || ' NO AUTHENTICATION';

  EXECUTE IMMEDIATE
    'ALTER USER ' || l_admin_user ||
    ' IDENTIFIED BY "' || REPLACE(l_admin_password, '"', '""') || '"';

  EXECUTE IMMEDIATE
    'ALTER USER ' || l_admin_user ||
    ' DEFAULT TABLESPACE ' || l_default_tablespace;

  EXECUTE IMMEDIATE
    'ALTER USER ' || l_admin_user ||
    ' TEMPORARY TABLESPACE ' || l_temp_tablespace;

  EXECUTE IMMEDIATE
    'ALTER USER ' || l_admin_user ||
    ' QUOTA UNLIMITED ON ' || l_default_tablespace;

  FOR i IN 1 .. l_privs.COUNT LOOP
    EXECUTE IMMEDIATE 'GRANT ' || l_privs(i) || ' TO ' || l_admin_user;
  END LOOP;

  DBMS_OUTPUT.PUT_LINE('Created admin user ' || l_admin_user);
END;
/

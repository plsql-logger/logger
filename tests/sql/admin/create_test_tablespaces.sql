-- Create the prefixed permanent and temporary tablespaces of a Logger test
-- environment.
--
-- We rely on OMF/db_create_file_dest here so callers do not need to manage
-- datafile paths manually on shared databases.

set serveroutput on size unlimited
set feedback off
set verify off

DECLARE
  l_data_tablespace VARCHAR2(30) := UPPER('&1');
  l_temp_tablespace VARCHAR2(30) := UPPER('&2');
  l_existing NUMBER;
  l_db_create_file_dest VARCHAR2(4000);
BEGIN
  SELECT value
  INTO l_db_create_file_dest
  FROM v$parameter
  WHERE name = 'db_create_file_dest';

  IF l_db_create_file_dest IS NULL THEN
    RAISE_APPLICATION_ERROR(
      -20021,
      'db_create_file_dest is not set; automatic test tablespace creation requires OMF.'
    );
  END IF;

  -- Cleanup drops both tablespaces. Never adopt one that someone else created.
  SELECT COUNT(*)
  INTO l_existing
  FROM dba_tablespaces
  WHERE tablespace_name IN (l_data_tablespace, l_temp_tablespace);

  IF l_existing > 0 THEN
    RAISE_APPLICATION_ERROR(-20022, 'A test tablespace already exists.');
  END IF;

  EXECUTE IMMEDIATE
    'CREATE TABLESPACE ' || l_data_tablespace ||
    ' DATAFILE SIZE 100M AUTOEXTEND ON NEXT 50M MAXSIZE UNLIMITED';
  DBMS_OUTPUT.PUT_LINE('Created tablespace ' || l_data_tablespace);

  EXECUTE IMMEDIATE
    'CREATE TEMPORARY TABLESPACE ' || l_temp_tablespace ||
    ' TEMPFILE SIZE 50M AUTOEXTEND ON NEXT 25M MAXSIZE UNLIMITED';
  DBMS_OUTPUT.PUT_LINE('Created temporary tablespace ' || l_temp_tablespace);
END;
/

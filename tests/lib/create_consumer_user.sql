-- create_consumer_user.sql — Create consumer user with minimal privileges
--
-- Parameters:
--   &1  username
--   &2  password
--   &3  default tablespace  (e.g. USERS)
--   &4  temporary tablespace (e.g. TEMP)
--
-- Usage:
--   @create_consumer_user.sql CONSUMER mypass USERS TEMP
--

set verify off

define consumer_user = "&1"
define consumer_password = "&2"
define consumer_default_tablespace = "&3"
define consumer_temp_tablespace = "&4"

CREATE USER &consumer_user NO AUTHENTICATION
/

ALTER USER &consumer_user IDENTIFIED BY "&consumer_password"
/

ALTER USER &consumer_user DEFAULT TABLESPACE &consumer_default_tablespace
/

ALTER USER &consumer_user TEMPORARY TABLESPACE &consumer_temp_tablespace
/

ALTER USER &consumer_user QUOTA 0 ON &consumer_default_tablespace
/

GRANT CREATE SESSION TO &consumer_user
/

GRANT CREATE SYNONYM TO &consumer_user
/

-- Lets the test harness create its own tests/lib/test_asserts_pkg.sql copy
-- in this schema. Unlike the logger package itself (real product code one
-- owner schema shares out to many consumers), test_asserts is disposable
-- test scaffolding scoped to this one schema's own test run, so it's owned
-- here rather than granted/synonym'd in from the logger owner schema.
GRANT CREATE PROCEDURE TO &consumer_user
/

PROMPT Consumer user &consumer_user created successfully.

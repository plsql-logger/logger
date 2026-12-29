-- Creates a schema for Logger installation.
--
-- Parameters:
--   &1  schema name
--   &2  default tablespace   (e.g. USERS)
--   &3  temporary tablespace (e.g. TEMP)
--   &4  password
--
-- Usage (as SYSTEM or a user with the DBA role):
--   @create_user.sql LOGGER_USER USERS TEMP mypassword
--
-- This file is the canonical source for release artifacts. The next build
-- will pick up any changes here into the generated release zip.
whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
set verify off

define logger_user_username = "&1"
define logger_user_default_tablespace = "&2"
define logger_user_temp_tablespace = "&3"
define logger_user_password = "&4"

create user &logger_user_username identified by "&logger_user_password"
  default tablespace &logger_user_default_tablespace
  temporary tablespace &logger_user_temp_tablespace
  quota unlimited on &logger_user_default_tablespace;
undefine logger_user_password

grant create session, create view, create job, create table, create sequence,
      create trigger, create procedure to &logger_user_username;

prompt User &logger_user_username created successfully.
prompt Connect as &logger_user_username and run logger_install.sql.

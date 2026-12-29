set sqlprompt ''
set feedback off
-- The spooled dbms_preprocessor output must be identical under SQLcl and
-- SQL*Plus: FORMAT WRAPPED keeps blank lines and leading whitespace (plain
-- SQL*Plus strips both), TRIMSPOOL ON drops the linesize padding, and LINESIZE
-- must exceed the longest line in logger.pkb or SQL*Plus wraps it mid-token.
set linesize 32767
set serverout on format wrapped
set termout off
set verify off
set trimspool on

define output_file = '&1'

variable v_error varchar2(4000)
exec :v_error := null

begin
  if '&&output_file' is null then
    raise_application_error(-20000, 'gen_no_op.sql requires an output file path');
  end if;
end;
/

alter package logger compile body PLSQL_CCFLAGS='NO_OP:TRUE';

spool &&output_file

prompt create or replace

begin
    dbms_preprocessor.print_post_processed_source (
       object_type    => 'PACKAGE BODY',
       schema_name    => USER,
       object_name    => 'LOGGER');
exception
  when others then
    :v_error := sqlerrm;
end;
/

prompt /

spool off

alter package logger compile body PLSQL_CCFLAGS='NO_OP:FALSE';

begin
  if :v_error is not null then
    raise_application_error(-20000, :v_error);
  end if;
end;
/

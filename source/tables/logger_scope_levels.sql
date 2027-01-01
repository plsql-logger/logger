declare
  l_count pls_integer;
begin
  select count(1)
  into l_count
  from user_tables
  where table_name = 'LOGGER_SCOPE_LEVELS';

  if l_count = 0 then
    execute immediate q'!
create table logger_scope_levels(
  scope varchar2(1000 byte) not null,
  logger_level varchar2(20) not null,
  expires_utc date,
  constraint logger_scope_levels_pk primary key (scope) enable,
  constraint logger_scope_levels_ck1 check (logger_level in ('OFF','PERMANENT','ERROR','WARNING','INFORMATION','DEBUG','TIMING')),
  constraint logger_scope_levels_ck2 check (scope = lower(scope))
)
    !';
  end if;

  execute immediate q'!comment on table logger_scope_levels is 'Logger levels for a scope and everything below it. Maintained by logger.set_scope_level'!';
  execute immediate q'!comment on column logger_scope_levels.scope is 'Lowercase scope without a wildcard. Orders covers orders and orders.invoice, not orders2'!';
  execute immediate q'!comment on column logger_scope_levels.logger_level is 'Level for sessions without an active client override'!';
  execute immediate q'!comment on column logger_scope_levels.expires_utc is 'The rule is ignored from this UTC time on. NULL means that it does not expire'!';
end;
/

-- Disposable owner. Arguments are the previous version and a disposable consumer.
begin
  if logger.g_logger_version <> '&1' or nvl(logger.get_pref('LOGGER_VERSION'), '?') <> '&1' then
    raise_application_error(-20100, 'Unexpected source installation');
  end if;
end;
/
grant execute on logger to &2;
grant read, delete on logger_logs to &2;

create table patch_hits(id number primary key);
create procedure patch_plugin(p in logger.rec_logger_log) is
begin
  insert into patch_hits values (p.id);
end;
/
exec logger.set_pref('PATCH_TEST','MARKER','keep me')
exec logger.set_pref('LOGGER','PURGE_AFTER_DAYS','47')
exec logger.set_pref('LOGGER','PLUGIN_FN_ERROR','PATCH_PLUGIN')
commit;
exec logger_configure
exec logger.set_level('WARNING')
exec logger.log_error('prior release','patch.before','original details',p_ref_id => 'patch-1')
create table patch_before as
  select l.id, l.time_stamp from logger_logs l join patch_hits h on h.id = l.id
   where l.scope = 'patch.before';
declare
  n number;
begin
  select count(*) into n from patch_before;
  if n <> 1 then raise_application_error(-20100,'Source plugin did not record the original log'); end if;
end;
/

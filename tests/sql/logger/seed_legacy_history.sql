-- Permanent probes survive any scheduled retention run during the upgrade.
comment on table logger_logs is 'Customer table comment';
comment on column logger_logs.time_stamp is 'Customer timestamp comment';
insert into logger_logs (id, logger_level, text, time_stamp, scn)
values (logger_logs_seq.nextval, 1, 'legacy winter', timestamp '2024-01-15 12:34:56.123456', 12345678901234);
insert into logger_logs (id, logger_level, text, time_stamp, scn)
values (logger_logs_seq.nextval, 1, 'legacy summer', timestamp '2024-07-15 12:34:56.654321', null);
commit;

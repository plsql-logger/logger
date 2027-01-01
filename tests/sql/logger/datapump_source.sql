begin
  logger.set_ref_id('DP-REF');
  for i in 1..500 loop
    logger.log('row ' || i, 'dp.probe', rpad('x', 5000, 'x'));
  end loop;
  logger.log_permanent('keep me', 'dp.probe');
  logger.set_pref('CUST', 'DP_PREF', 'kept');
  commit;
  logger.set_level('ERROR', 'dp-client', null, 24);
  logger.set_scope_level('dp.quiet', 'OFF', null);
  logger.set_scope_level('dp.history', 'ERROR', null);
  logger.set_pref('LOGGER', 'ERROR_HISTORY', '5');
  dbms_scheduler.disable('LOGGER_PURGE_JOB');
end;
/

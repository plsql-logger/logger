# Keep the fixture byte-for-byte intact. Only the test copy adds diagnostics.
prepare_311() {
  local fixture
  fixture=$(cd "$(dirname "${BASH_SOURCE[0]}")/../fixtures/oraopensource-3.1.1" && pwd) || return 1
  (cd "$fixture" && sha256sum -c SHA256SUMS) || return 1
  # SQLcl prints the errors automatically. SQL*Plus only prints a warning.
  sed '/^create or replace trigger biu_logger_prefs$/i prompt BEGIN 3.1.1 BIU_LOGGER_PREFS
       /^alter trigger biu_logger_prefs disable;/i show errors trigger biu_logger_prefs\nprompt END 3.1.1 BIU_LOGGER_PREFS' \
    "$fixture/logger_install.sql" >"$1" || return 1
  cat >>"$1" <<'SQL'

whenever sqlerror exit failure rollback
declare
  n number;
begin
  select count(*) into n from user_objects where status <> 'VALID';
  if n <> 0 then raise_application_error(-20100, 'Invalid objects after 3.1.1 install: ' || n); end if;
  select count(*) into n from user_triggers
   where trigger_name = 'BIU_LOGGER_PREFS' and status = 'ENABLED';
  if n <> 1 then raise_application_error(-20100, 'Missing or disabled BIU_LOGGER_PREFS'); end if;
end;
/
prompt 3.1.1 objects valid
SQL
}

# Pass the complete log through. No exception outside this one trigger DDL.
check_311_log() {
  awk '
    { print }
    /^BEGIN 3[.]1[.]1 BIU_LOGGER_PREFS[[:space:]]*$/ { active=1 }
    /^END 3[.]1[.]1 BIU_LOGGER_PREFS[[:space:]]*$/ { active=0 }
    /^3[.]1[.]1 objects valid[[:space:]]*$/ { valid=1 }
    active && /^[[:space:]]*[0-9]+\/[0-9]+[[:space:]]+PLS-00049: [^:]*\047NEW[.]PREF_TYPE\047[[:space:]]*$/ {
      if (!known++) print "Known 3.1.1 diagnostic: BIU_LOGGER_PREFS references NEW.PREF_TYPE before the column exists"
      next
    }
    active && /^Warning: Trigger created with compilation errors[.]/ { next }
    /(ORA|PLS|SP2)-[0-9]+|Error report -|Warning: .*compilation errors/ { failed=1 }
    END {
      if (!known || active || !valid) print "Incomplete 3.1.1 trigger or validity check" > "/dev/stderr"
      exit (failed || !known || active || !valid)
    }
  '
}

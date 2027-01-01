#!/usr/bin/env bash
# Explicit opt-ins only. Use separate disposable owners on a test database.
set -euo pipefail
dir=$(cd "$(dirname "$0")" && pwd)
. "$dir/lib/admin_env.sh"
. "$dir/lib/sqlplus.sh"
. "$dir/lib/harness.sh"
. "$dir/lib/artifact.sh"
VERSION=$(<"$dir/../VERSION")
RELEASE_ZIP='' PREPARED='' SNAPSHOT=''
locked='' src='' dst='' patch_owner='' patch_consumer=''
stages=()
sources=()
versions=()
previous=''
while (( $# )); do
  case $1 in
    --release-zip) RELEASE_ZIP=${2:?Missing ZIP}; shift ;;
    --prepared-artifact) PREPARED=${2:?Missing snapshot}; shift ;;
    --upgrade-from)
      if (( ! ${#sources[@]} )); then stages+=(release_upgrades); fi
      sources+=("${2:?Missing previous release ZIP}"); shift ;;
    --compat) stages+=(upgrade guards optional_jobs) ;;
    --locked-job) stages+=(locked_job) ;;
    --datapump) stages+=(datapump) ;;
    *) die "Unknown option: $1" ;;
  esac
  shift
done
[[ -n $RELEASE_ZIP$PREPARED && ${#stages[@]} -gt 0 ]] ||
  die 'Supply --release-zip FILE and select --upgrade-from, --compat, --locked-job or --datapump'
cleanup() {
  if [[ -n $SNAPSHOT ]]; then rm -rf -- "$SNAPSHOT"; fi
  if [[ -n $previous ]]; then rm -rf -- "$previous"; fi
}
trap cleanup EXIT
select_release
product="$PREPARED/extracted"
SQL_CLI=$(oracle_sql_cmd)
export SQL_CLI

# Check all owners before installing anything. Accept ordinary Oracle names only.
declare -A names=()
empty_owner() {
  local key=$1 name
  [[ -n ${!key:-} ]] || die "Set $key"
  require_empty_schema "${!key}"
  name=$(run_scalar_query "${!key}" "select case when regexp_like(user,'^[A-Z][A-Z0-9_]*$','c')
    then user else '!' end from dual;")
  [[ $name =~ ^[A-Z][A-Z0-9_]*$ ]] || die "Expected simple uppercase schema name for $key"
  [[ -z ${names[$name]:-} ]] || die "Duplicate owner: $name"
  names[$name]=$key
  printf -v "$2" '%s' "$name"
}
for stage in "${stages[@]}"; do
  case $stage in
    release_upgrades)
      previous=$(mktemp -d)
      for archive in "${sources[@]}"; do
        [[ ${archive##*/} =~ ^logger_([0-9]{2}\.[0-9]+\.[0-9]+)\.zip$ ]] ||
          die 'Expected logger_YY.N.patch.zip as the upgrade source'
        version=${BASH_REMATCH[1]}
        printf '%s\n' "$version" "$VERSION" | sort -V -cu ||
          die "Upgrade source must precede $VERSION"
        versions+=("$version")
        prepare_release "$archive" "$version" "$previous/$version"
        if [[ $version == 27.1.0 ]]; then
          # Local builds of 27.1.0 also exist. Test the published bytes.
          echo "cacf0f7cd7e1a9087dbcdf25e98316723e06ea799a394bbd95080cb6d4d99e5e  $previous/$version/archive.zip" | sha256sum -c -
        fi
      done
      empty_owner PATCH_CONNECT patch_owner
      empty_owner PATCH_CONSUMER_CONNECT patch_consumer ;;
    upgrade) empty_owner UPGRADE_CONNECT unused ;;
    guards) empty_owner GUARD_CONNECT unused ;;
    optional_jobs) empty_owner MIN_CONNECT unused; empty_owner JOB_CONNECT unused ;;
    locked_job)
      : "${LOCK_ADMIN_CONNECT:?Set LOCK_ADMIN_CONNECT}"
      empty_owner LOCK_OWNER_CONNECT locked ;;
    datapump)
      command -v expdp >/dev/null && command -v impdp >/dev/null || die 'Install expdp and impdp'
      [[ ${DP_DIRECTORY:-} =~ ^[A-Z][A-Z0-9_]*$ ]] || die 'Set DP_DIRECTORY to a directory object name'
      empty_owner DP_SOURCE_CONNECT src
      empty_owner DP_TARGET_CONNECT dst ;;
  esac
done

# Reuse the two disposable accounts only after a successful uninstall.
release_upgrades() {
  local version count
  log_test_versions "$PATCH_CONNECT"
  for version in "${versions[@]}"; do
    log "Direct upgrade $version -> $VERSION"
    check_prepared_release "$previous/$version" "$version"
    check_prepared_release "$PREPARED" "$VERSION"
    require_empty_schema "$PATCH_CONNECT"
    sql_exec "$PATCH_CONNECT" "$previous/$version/extracted/logger_install.sql"
    sql_exec "$PATCH_CONNECT" "$dir/sql/logger/seed_release.sql" "$version" "$patch_consumer"
    sql_exec "$PATCH_CONNECT" "$product/logger_install.sql"
    sql_exec "$PATCH_CONNECT" "$dir/sql/logger/check_release_upgrade.sql" "$VERSION" "$patch_consumer"
    count=$(run_scalar_query "$PATCH_CONSUMER_CONNECT" "
      exec $patch_owner.logger.log_error('release probe','patch.consumer')
      select count(*) from $patch_owner.logger_logs
       where scope='patch.consumer' and text='release probe';")
    [[ $count == 1 ]] || die 'Upgraded consumer could not write and read its log'
    sql_exec "$PATCH_CONNECT" "$product/uninstall_logger.sql"
    require_empty_schema "$PATCH_CONNECT"
    log "Direct upgrade $version -> $VERSION passed"
  done
}

upgrade() { "$dir/test-upgrade-compat.sh" "$product"; }
guards() { "$dir/test-install-guards.sh" "$product"; }
optional_jobs() { "$dir/test-optional-jobs.sh" --prepared-artifact "$PREPARED"; }

locked_job() {
  local token
  token=$(run_scalar_query "$LOCK_OWNER_CONNECT" 'select rawtohex(sys_guid()) from dual;')
  [[ $token =~ ^[0-9A-F]{32}$ ]] || die 'Missing owner token'
  sql_exec "$LOCK_OWNER_CONNECT" "$product/logger_install.sql"
  sql_exec "$LOCK_OWNER_CONNECT" "$dir/sql/logger/prepare_locked_job.sql" "$token"
  sql_exec "$LOCK_ADMIN_CONNECT" "$dir/sql/admin/test_locked_job.sql" "$locked" "$token"
  sql_exec "$LOCK_OWNER_CONNECT" "$product/uninstall_logger.sql"
}

datapump() {
  local id
  id=$(run_scalar_query "$DP_SOURCE_CONNECT" 'select rawtohex(sys_guid()) from dual;')
  [[ $id =~ ^[0-9A-F]{32}$ ]] || die 'Missing dump ID'
  sql_exec "$DP_SOURCE_CONNECT" "$product/logger_install.sql"
  sql_exec "$DP_SOURCE_CONNECT" "$dir/sql/logger/datapump_source.sql"
  echo "Data Pump files: $DP_DIRECTORY/logger_$id"
  # Supply the login on stdin, never in the command line or parameter files.
  expdp directory="$DP_DIRECTORY" dumpfile="logger_$id.dmp" logfile="logger_$id-exp.log" \
    schemas="$src" <<<"$DP_SOURCE_CONNECT"
  impdp directory="$DP_DIRECTORY" dumpfile="logger_$id.dmp" logfile="logger_$id-imp.log" \
    remap_schema="$src:$dst" <<<"$DP_TARGET_CONNECT"
  sql_exec "$DP_TARGET_CONNECT" "$dir/sql/logger/datapump_target.sql" "$src"
  sql_exec "$DP_TARGET_CONNECT" "$product/logger_install.sql"
  sql_exec "$DP_TARGET_CONNECT" "$dir/../source/install/check_validity.sql"
}

# A failed stage stops its own dependent steps. Always collect the other outcomes.
rc=0
for stage in "${stages[@]}"; do
  log "Starting $stage"
  check_prepared_release "$PREPARED" "$VERSION"
  set +e
  (set -e; "$stage")
  result=$?
  set -e
  log "$stage exit=$result"
  if (( result != 0 )); then rc=1; fi
done
exit "$rc"

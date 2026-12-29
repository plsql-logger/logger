# A trusted release and its adjacent sha256sum file. Prepare once before
# provisioning. Workers check the private snapshot instead of reopening input.
artifact_fingerprint() (
  set -o pipefail
  cd "$1" || exit 1
  tar --sort=name --mtime=@0 -cf - archive.zip extracted | sha256sum
)

prepare_release() (
  set -euo pipefail
  local archive=$1 version=$2 dest=$3 file
  [[ -f $archive && -f $archive.sha256 ]] || { echo "Expected ZIP and adjacent .sha256 file" >&2; exit 1; }
  mkdir "$dest" || exit 1
  cp -- "$archive" "$dest/archive.zip" || exit 1
  printf '%s  %s\n' "$(sha256sum <"$dest/archive.zip" | cut -d' ' -f1)" "${archive##*/}" |
    cmp - "$archive.sha256" || { echo "Release checksum mismatch" >&2; exit 1; }
  cd "$dest" || exit 1
  unzip -q archive.zip -d extracted </dev/null || exit 1
  [[ -z $(find extracted -type l -print -quit) ]] || { echo "Unexpected link in ZIP" >&2; exit 1; }
  printf '%s\n' "$version" | cmp - extracted/VERSION || { echo "Wrong release version" >&2; exit 1; }
  for file in logger_install.sql logger_no_op.sql uninstall_logger.sql create_user.sql \
      scripts/{create_logger_synonyms,grant_logger_to_user,grant_logger_reader,grant_logger_apex_reader,migrate_logger_logs_utc}.sql; do
    [[ -s extracted/$file && -f extracted/$file ]] || { echo "Missing release file: $file" >&2; exit 1; }
  done
  artifact_fingerprint . >receipt
)

check_prepared_release() (
  set -euo pipefail
  cd "$1" || exit 1
  printf '%s\n' "$2" | cmp - extracted/VERSION || exit 1
  artifact_fingerprint . | cmp - receipt || exit 1
  sha256sum archive.zip
)

# Call after installing the caller's cleanup trap. Only SNAPSHOT is ours.
select_release() {
  if [[ -n $RELEASE_ZIP ]]; then
    [[ -z $PREPARED ]] || die 'Choose one release input'
    SNAPSHOT=$(mktemp -d)
    PREPARED="$SNAPSHOT/prepared"
    prepare_release "$RELEASE_ZIP" "$VERSION" "$PREPARED"
  fi
  PREPARED=$(cd "$PREPARED" && pwd)
  check_prepared_release "$PREPARED" "$VERSION"
}

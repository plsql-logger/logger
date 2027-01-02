#!/usr/bin/env bash

set -e

# Force a deterministic (English) locale for the SQL client's own messages.
# The error-marker scan below matches literal English text; a localized
# client would otherwise print e.g. "Fehlerbericht -" instead of "Error
# report -" and the scan would silently miss it. SQLcl is a JVM app and
# derives its locale from LANG, not LC_ALL (confirmed empirically: LC_ALL=C
# alone left it on the inherited LANG=de_DE.UTF-8 and printed German) -- both
# are set here to be safe for either client.
export LC_ALL=C
export LANG=C

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# BUILD_LOG_DIR override: for callers that need the log written somewhere
# other than build/logs/ next to this script (e.g. a read-only checkout).
_LOG_DIR="${BUILD_LOG_DIR:-$_SCRIPT_DIR/logs}"
_BUILD_TIMESTAMP="${LOGGER_TEST_RUN_TIMESTAMP:-$(date '+%Y-%m-%d_%H-%M-%S')}"

VERSION_NUMBER="$(<"$_SCRIPT_DIR/../VERSION")"
SQL_CONNECTION=""
OUTPUT_ZIP=""
OUTPUT_DIR=""

usage() {
  cat <<'EOF'
Usage:
  ./build.sh --connect SQL_CONNECTION [options]
  ./build.sh [-v VERSION] [options] SQL_CONNECTION [Y|N]

Use a dedicated empty schema. The build refuses existing objects.

Options:
  --connect STRING      Schema connection or wallet alias. LOGGER_CONNECT sets the default.
  -v, --version VERSION Override the repository VERSION (YY.N.patch).
  --output-zip PATH     Artifact zip destination. Default: releases/logger_<version>.zip.
  --output-dir PATH     Use an empty or unchanged Logger output directory.
  INCLUDE_RELEASE_FOLDER  Legacy Y/N positional; Y keeps releases/<version>/. Default: N.
  --help                Show this help text.

The build assembles all sources in a temporary directory and runs a full
validation cycle against the given database (install, validity check, no-op
and uninstall generation, uninstall, no-op install). Outputs are only
materialized when the complete cycle succeeds. The cycle uses SQLcl (sql)
when available and falls back to SQL*Plus; set SQL_CLI to force a client.

Use ./build-fresh.sh to run the same host-side build against a disposable
Oracle Free container without providing a connection. The host still needs
Podman, a real Oracle SQL client, and zip.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --help)
      usage
      exit 0
      ;;
    --connect)
      SQL_CONNECTION="${2:?Missing --connect value}"
      shift 2
      ;;
    -v|--version)
      VERSION_NUMBER="${2:-}"
      if [ -z "$VERSION_NUMBER" ]; then
        echo "Error: -v requires a version number."
        exit 1
      fi
      shift 2
      ;;
    --output-zip)
      OUTPUT_ZIP="${2:-}"
      if [ -z "$OUTPUT_ZIP" ]; then
        echo "Error: --output-zip requires a path."
        exit 1
      fi
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="${2:-}"
      if [ -z "$OUTPUT_DIR" ]; then
        echo "Error: --output-dir requires a path."
        exit 1
      fi
      shift 2
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "Error: unknown option $1 (see --help)" >&2
      exit 1
      ;;
    *)
      break
      ;;
  esac
done

if [[ -n "$SQL_CONNECTION" && $# -ne 0 ]]; then
  echo "Unexpected positional argument with --connect" >&2
  exit 2
fi
SQL_CONNECTION=${SQL_CONNECTION:-${1:-${LOGGER_CONNECT:-}}}
INCLUDE_RELEASE_FOLDER=${2:-N}
INCLUDE_RELEASE_FOLDER=$(echo "$INCLUDE_RELEASE_FOLDER" | awk '{print toupper($0)}')

if [ -z "${VERSION_NUMBER}" ] || [ -z "${SQL_CONNECTION}" ]; then
  usage >&2
  exit 1
fi

if [[ ! $VERSION_NUMBER =~ ^[0-9]{2}\.[0-9]+\.[0-9]+$ ]]; then
    echo "Error: Version '$VERSION_NUMBER' does not match the required format YY.N.patch"
    exit 1
fi

if ! command -v zip &> /dev/null; then
    echo "Error: 'zip' is not installed. Please install zip to build the release."
    exit 1
fi

# The validation cycle runs with SQLcl or SQL*Plus interchangeably; prefer
# SQLcl, fall back to SQL*Plus. Set SQL_CLI to force a specific client.
# Several distros ship an unrelated 'sql' executable (e.g. Fedora's parallel
# package) -- verify the product banner before accepting the ambiguous
# command name, instead of letting a wrong binary fail silently downstream.
. "$_SCRIPT_DIR/../tests/lib/oracle_cli.sh"
SQL_CLI="$(oracle_sql_cmd)" || exit 1

# Resolve caller-relative output paths before loading source fragments.
[[ -z "$OUTPUT_ZIP" || "$OUTPUT_ZIP" = /* ]] || OUTPUT_ZIP="$PWD/$OUTPUT_ZIP"
[[ -z "$OUTPUT_DIR" || "$OUTPUT_DIR" = /* ]] || OUTPUT_DIR="$PWD/$OUTPUT_DIR"
[[ "$_LOG_DIR" = /* ]] || _LOG_DIR="$PWD/$_LOG_DIR"

# Start logging only after argument validation so --help and usage errors
# do not leave empty log files behind.
case ${OSTYPE:-} in
  msys*|cygwin*) echo 'Note: the build is not tested in MSYS2, Git Bash or Cygwin. Use WSL if it fails.' >&2 ;;
esac
mkdir -p "$_LOG_DIR"
_LOG_FILE="$_LOG_DIR/${_BUILD_TIMESTAMP}_$$_build.log"
(umask 077; set -C; : >"$_LOG_FILE")
cd "$_SCRIPT_DIR"
# macOS ships Bash 3.2, which cannot wait for a process substitution.
start_log() {
  local pipe
  pipe=$(mktemp -d)
  mkfifo "$pipe/log"
  tee -a "$_LOG_FILE" <"$pipe/log" &
  log_pid=$!
  exec >"$pipe/log" 2>&1
  rm -r "$pipe"
}
exec 3>&1 4>&2
start_log
printf 'Logging to %s\n' "$_LOG_FILE"

VERSION_MAJOR=$(echo "$VERSION_NUMBER" | cut -d'.' -f1)
VERSION_MINOR=$(echo "$VERSION_NUMBER" | cut -d'.' -f2)
VERSION_PATCH=$(echo "$VERSION_NUMBER" | cut -d'.' -f3)

echo "Building release $VERSION_NUMBER..."

# Build entirely in a temp dir; only the configured outputs are materialized on success
RELEASE_FOLDER=$(mktemp -d)
trap 'rm -rf "$RELEASE_FOLDER"' EXIT
RELEASE_FOLDER_ABS="$RELEASE_FOLDER"
RELEASES_DIR=../releases
DEFAULT_OUTPUT_ZIP="$RELEASES_DIR/logger_$VERSION_NUMBER.zip"
if [ -z "$OUTPUT_ZIP" ]; then
  OUTPUT_ZIP="$DEFAULT_OUTPUT_ZIP"
fi
if [ -z "$OUTPUT_DIR" ] && [ "$INCLUDE_RELEASE_FOLDER" = "Y" ]; then
  OUTPUT_DIR="$RELEASES_DIR/$VERSION_NUMBER"
fi
# The marker covers the complete tree, including hidden files and empty
# directories. Never trust a marker alone or follow a destination symlink.
# Older macOS versions have shasum instead of sha256sum.
sha256=(sha256sum)
sha256sum </dev/null >/dev/null 2>&1 || sha256=(shasum -a 256)
output_digest() (
  set -o pipefail
  cd "$1" || exit 1
  # A build contains only files and directories.
  [[ -z "$(find . ! -type f ! -type d)" ]] || exit 1
  {
    {
      find . -type f ! -path ./.logger-build -exec "${sha256[@]}" {} + &&
        find . -type d
    } | sort &&
      # Types and permissions. ls sorts the names.
      find . ! -path ./.logger-build -exec ls -ld {} + | cut -c 1-10
  } | "${sha256[@]}"
)

# Absolute path without "." and "..". It does not have to exist.
# With "physical" symlinks are resolved first, as the system does it.
resolve_path() (
  set -f
  IFS=/
  path=""
  for part in $2; do
    case $part in
      ''|.) ;;
      ..) path=${path%/*} ;;
      *)
        path="$path/$part"
        if [[ $1 == physical && -L "$path" ]]; then
          path=$(readlink -f "$path") || exit 1
          path=${path%/}
        fi
        ;;
    esac
  done
  printf '%s\n' "${path:-/}"
)

check_output_dir() {
  local dir="$1" digest
  [[ ! -L "$dir" ]] || return 1
  [[ -e "$dir" ]] || return 0
  [[ -d "$dir" ]] || return 1
  local entry
  entry=$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit) || return 1
  [[ -n "$entry" ]] || return 0
  [[ -f "$dir/.logger-build" && ! -L "$dir/.logger-build" ]] || return 1
  digest=$(output_digest "$dir") || return 1
  [[ $(<"$dir/.logger-build") == "$digest" ]]
}

if [[ -n "$OUTPUT_DIR" ]]; then
  [[ "$OUTPUT_DIR" = /* ]] || OUTPUT_DIR="$PWD/$OUTPUT_DIR"
  [[ "$OUTPUT_ZIP" = /* ]] || OUTPUT_ZIP="$PWD/$OUTPUT_ZIP"
  resolved_dir=$(resolve_path physical "$OUTPUT_DIR") || resolved_dir=""
  OUTPUT_DIR=$(resolve_path logical "$OUTPUT_DIR")
  # An unresolvable ZIP path counts as inside the directory.
  resolved_zip=$(resolve_path physical "$OUTPUT_ZIP") || resolved_zip=$OUTPUT_DIR
  if [[ $OUTPUT_DIR == / || $OUTPUT_DIR != "$resolved_dir" ||
        $resolved_zip == "$OUTPUT_DIR" || $resolved_zip == "$OUTPUT_DIR"/* ]] || ! check_output_dir "$OUTPUT_DIR"; then
    echo "Refusing unsafe or modified output directory: $OUTPUT_DIR" >&2
    exit 1
  fi
fi
INSTALL="$RELEASE_FOLDER/logger_install.sql"
NO_OP="$RELEASE_FOLDER/logger_no_op.sql"
NO_OP_PKB="$RELEASE_FOLDER/logger_no_op.pkb"
START_DIR="$PWD"

# These folders ship completely. Ignored local files do not show up in Git.
unexpected=$(find ../source/scripts ../docs ! -type d \( ! -type f -o -path '*/.*' -o -path '*/_tmp*' \
    -o -name TODO.md -o -name login.sql -o ! -name '*.sql' ! -name '*.md' \
       ! -path '../docs/assets/banner.svg' ! -path '../docs/assets/documentation.svg' \
       ! -path '../docs/assets/logo.svg' ! -path '../docs/assets/mini.svg' \))
if [[ -n "$unexpected" ]]; then
    printf 'Error: unexpected files would be shipped:\n%s\n' "$unexpected" >&2
    exit 1
fi

substitute_version() {
    local file="$1"
    local tmp_file
    tmp_file=$(mktemp)
    sed -e "s/x\.x\.x/$VERSION_NUMBER/g" \
        -e "s/\(g_logger_version_major constant pls_integer := \)[0-9]*/\1$VERSION_MAJOR/g" \
        -e "s/\(g_logger_version_minor constant pls_integer := \)[0-9]*/\1$VERSION_MINOR/g" \
        -e "s/\(g_logger_version_patch constant pls_integer := \)[0-9]*/\1$VERSION_PATCH/g" \
        "$file" > "$tmp_file"
    mv "$tmp_file" "$file"
}

# Appends a source fragment (as a PROMPT label + its content + a blank line)
# to one or more assembled install targets. The PROMPT label is the file
# path relative to source/, derived from the ../source/-relative $file arg.
append_source() {
    local file="$1"
    shift
    local label="${file#../source/}"
    local target
    for target in "$@"; do
        printf 'PROMPT %s \n' "$label" >> "$target"
        cat "$file" >> "$target"
        printf '\n' >> "$target"
    done
}

# ─── Phase 1: Assemble logger_install.sql and logger_no_op.sql (partial) ─────

# Keep every distributed script standalone. These checks are shared by
# installation, uninstall and the stored validation procedure.
guard_block() {
    local mode="$1" file="$2"
    awk -v mode="$mode" -v guard="$file" '
        BEGIN { token = "@LOGGER_" toupper(guard) "_MODE@" }
        { sub(/\r$/, "") }
        /^[[:space:]]*\/[[:space:]]*$/ { slash = NR; count++; next }
        {
            hits = gsub(token, sprintf("%c%s%c", 39, mode, 39))
            markers += hits
            if (hits) $0 = $0 " -- " guard
            print
        }
        END {
            if (markers != 1 || count != 1 || slash != NR) {
                print "Invalid guard template: " FILENAME " (expected one " token " and one final slash)" > "/dev/stderr"
                exit 1
            }
            if (mode != "VALIDATE") print "/"
        }
    ' "../source/install/$file.sql"
}

append_validation() {
    local line found=0
    printf '%s\n' 'PROMPT procedures/validate_logger.sql'
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ $line =~ ^[[:space:]]*@LOGGER_VALIDATION_BLOCKS@[[:space:]]*$ ]]; then
            found=$((found + 1))
            guard_block VALIDATE check_schema
            guard_block VALIDATE check_indexes
        else
            printf '%s\n' "$line"
        fi
    done < ../source/procedures/validate_logger.sql
    if (( found != 1 )); then
        echo 'Expected exactly one @LOGGER_VALIDATION_BLOCKS@ in validate_logger.sql' >&2
        exit 1
    fi
}

# Check the rendered declarations in execution order, including their position
# relative to the table DDL and the stored procedure boundaries.
verify_guards() {
    awk -v expected="$2" '
        /@LOGGER_[A-Z_]+@/ { bad = 1 }
        {
            line = tolower($0)
            gsub(/[[:space:]]/, "", line)
            if (line ~ /^c_modeconstant/) {
                sub(/^c_modeconstantvarchar2\([0-9]+\):=/, "", line)
                gsub(/\047/, "", line)
                sub(/;--/, ":", line)
                seen = seen line " "
            }
            if (line == "prompttables/logger_logs.sql") seen = seen "tables "
            if (line == "promptsequences/logger_apx_items_seq.sql") seen = seen "sequences "
            if (line == "promptremovingloggerobjects") seen = seen "remove "
            if (line == "createorreplaceprocedurevalidate_logger") {
                procedure = 1
                seen = seen "procedure "
            }
            if (procedure && line == "/") bad = 1
            if (line == "endvalidate_logger;") {
                procedure = 0
                seen = seen "end "
            }
        }
        END {
            if (bad || seen != expected " ") {
                print "Invalid guard layout in " FILENAME ": " seen > "/dev/stderr"
                exit 1
            }
        }
    ' "$1"
}

guard_header() {
    printf '%s\n' 'whenever oserror exit failure rollback' 'whenever sqlerror exit failure rollback' \
        '-- Compare names exactly, also in a session with NLS_COMP=LINGUISTIC.' \
        'alter session set nls_comp = binary;'
    guard_block "$1" check_schema
}

guard_header INSTALL > "$INSTALL"
# A no-op installation in the same session leaves its flag behind, which
# would compile empty preference and APEX item triggers.
printf "alter session set plsql_ccflags=''\n/\n" >> "$INSTALL"
guard_block INSTALL check_indexes >> "$INSTALL"
append_source ../source/install/logger_install_prereqs.sql "$INSTALL"

guard_header NOOP > "$NO_OP"
printf "alter session set plsql_ccflags='logger_no_op_install:true'\n/\n" >> "$NO_OP"

#TABLES (both)
append_source ../source/tables/logger_logs.sql "$INSTALL" "$NO_OP"
append_source ../source/install/migrate_legacy_grants.sql "$INSTALL"
append_source ../source/tables/logger_prefs.sql "$INSTALL" "$NO_OP"
append_source ../source/tables/logger_logs_apex_items.sql "$INSTALL" "$NO_OP"
append_source ../source/tables/logger_prefs_by_client_id.sql "$INSTALL" "$NO_OP"
append_source ../source/tables/logger_scope_levels.sql "$INSTALL" "$NO_OP"

# Establish table identity before creating sequences, even on a partial run.
append_source ../source/sequences/logger_logs_seq.sql "$INSTALL"
append_source ../source/sequences/logger_apx_items_seq.sql "$INSTALL"
guard_block CREATE check_indexes >> "$INSTALL"

#VIEWS (both)
append_source ../source/views/logger_logs_5_min.sql "$INSTALL" "$NO_OP"
append_source ../source/views/logger_logs_60_min.sql "$INSTALL" "$NO_OP"

# Both variants need the actual LOGGER spec and body before dependent objects.
append_package_dependents() {
    append_source ../source/triggers/biu_logger_prefs.sql "$1"
    append_source ../source/triggers/biu_logger_apex_items.sql "$1"
    append_source ../source/views/logger_logs_terse.sql "$1"
}

#PACKAGES (install only). LOGGER calls LOGGER_BUFFER. The no-op body does not.
append_source ../source/packages/logger_buffer.pks "$INSTALL"
append_source ../source/packages/logger_buffer.pkb "$INSTALL"
append_source ../source/packages/logger.pks "$INSTALL"
append_source ../source/packages/logger.pkb "$INSTALL"

append_package_dependents "$INSTALL"
append_source ../source/triggers/aiud_logger_scope_levels.sql "$INSTALL"

#PROCEDURES (install only)
append_source ../source/procedures/logger_configure.sql "$INSTALL"
append_validation >> "$INSTALL"

#Post install (install only)
append_source ../source/install/post_install_configuration.sql "$INSTALL"

append_source ../source/jobs/logger_maintenance.sql "$INSTALL"
append_source ../source/install/installation_summary.sql "$INSTALL"

#Recompile logger_logs_terse (install only — NO_OP gets this after its packages in Phase 2)
printf '\nalter view logger_logs_terse compile;\n' >> "$INSTALL"

# Version substitution before running the install against the DB
substitute_version "$INSTALL"
verify_guards "$INSTALL" 'install:check_schema install:check_indexes tables sequences create:check_indexes procedure validate:check_schema validate:check_indexes end'


# Refuse to build over any existing schema objects. Never generate a
# cleanup script from a caller's existing objects.
echo "Checking empty build schema..."
require_empty_schema "$SQL_CONNECTION"

# ─── Phase 2b: Run install ────────────────────────────────────────────────────

echo "Running install..."
sql_client "$SQL_CONNECTION" <<EOF
whenever sqlerror exit failure
@$RELEASE_FOLDER_ABS/logger_install.sql
exit
EOF


# ─── Phase 2c: Check validity ─────────────────────────────────────────────────

echo "Checking object validity..."
sql_client "$SQL_CONNECTION" <<EOF
whenever sqlerror exit failure
@../source/install/check_validity.sql
exit
EOF


# ─── Phase 2d: Generate no-op package body ────────────────────────────────────

echo "Generating no-op package..."
sql_client "$SQL_CONNECTION" <<EOF
whenever sqlerror exit failure
@../source/install/gen_no_op.sql $NO_OP_PKB
exit
EOF

# The no-op body is spooled from dbms_output and therefore client-sensitive:
# without the FORMAT WRAPPED/TRIMSPOOL settings in gen_no_op.sql, SQL*Plus
# strips blank lines and pads every line to linesize. Fail fast instead of
# shipping a body that differs by client.
# SQLcl can add a blank line after the package body. Preserve internal
# lines (including literals) and remove only the gap before the final slash.
sed '/^end logger;$/ { n; /^$/d; }' "$NO_OP_PKB" >"$NO_OP_PKB.tmp"
mv "$NO_OP_PKB.tmp" "$NO_OP_PKB"

# The preprocessor expands $$plsql_unit_owner to the build user.
if grep -qi 'l_log_package_name' "$NO_OP_PKB"; then
    echo "Error: no-op stack lookup would embed the build schema"
    exit 1
fi
if grep -q '[[:blank:]]$' "$NO_OP_PKB"; then
    echo "Error: generated logger_no_op.pkb contains trailing whitespace (spool padding; check the client settings in gen_no_op.sql)"
    exit 1
fi
if ! grep -q '^$' "$NO_OP_PKB"; then
    echo "Error: generated logger_no_op.pkb lost its blank lines (check the client settings in gen_no_op.sql)"
    exit 1
fi


# ─── Phase 2e: Complete logger_no_op.sql assembly ────────────────────────────

printf '\n\nprompt *** logger.pks *** \n\n' >> "$NO_OP"
cat ../source/packages/logger.pks >> "$NO_OP"
printf '\n\nprompt *** logger.pkb *** \n\n' >> "$NO_OP"
cat "$NO_OP_PKB" >> "$NO_OP"
append_package_dependents "$NO_OP"
printf '\n\nprompt\n' >> "$NO_OP"
printf 'prompt *************************************************\n' >> "$NO_OP"
printf 'prompt Now executing LOGGER.STATUS...\n' >> "$NO_OP"
printf 'prompt ' >> "$NO_OP"
printf '\nbegin \n\tlogger.status; \nend;\n/\n\n' >> "$NO_OP"
printf 'prompt *************************************************\n' >> "$NO_OP"
printf '\n\n' >> "$NO_OP"

substitute_version "$NO_OP"
verify_guards "$NO_OP" 'noop:check_schema tables'


# ─── Phase 3a: Generate uninstall script ──────────────────────────────────────

echo "Generating uninstall script..."
sql_client "$SQL_CONNECTION" <<EOF
whenever sqlerror exit failure
define output_file = '$RELEASE_FOLDER_ABS/uninstall_logger.sql'
define version = $VERSION_NUMBER
@../source/install/gen_uninstall.sql
exit
EOF


guard_header UNINSTALL > "$RELEASE_FOLDER_ABS/uninstall.guard"
echo 'PROMPT Removing Logger objects' >> "$RELEASE_FOLDER_ABS/uninstall.guard"
cat "$RELEASE_FOLDER_ABS/uninstall_logger.sql" >> "$RELEASE_FOLDER_ABS/uninstall.guard"
mv "$RELEASE_FOLDER_ABS/uninstall.guard" "$RELEASE_FOLDER_ABS/uninstall_logger.sql"

verify_guards "$RELEASE_FOLDER_ABS/uninstall_logger.sql" 'uninstall:check_schema remove'

# ─── Phase 3b: Run uninstall ──────────────────────────────────────────────────

echo "Running uninstall..."
sql_client "$SQL_CONNECTION" <<EOF
whenever sqlerror exit failure
@$RELEASE_FOLDER_ABS/uninstall_logger.sql
exit
EOF


# ─── Phase 3c: Run no-op install ──────────────────────────────────────────────

echo "Running no-op install..."
sql_client "$SQL_CONNECTION" <<EOF
whenever sqlerror exit failure
@$RELEASE_FOLDER_ABS/logger_no_op.sql
@../source/install/check_validity.sql
exit
EOF


# Leave the schema reusable for the single-schema test runner.
echo "Removing no-op installation..."
sql_client "$SQL_CONNECTION" <<EOF
whenever sqlerror exit failure
@$RELEASE_FOLDER_ABS/uninstall_logger.sql
exit
EOF

# ─── Phase 3d: Scan the build log for error markers ───────────────────────────

# whenever sqlerror only reacts to SQL errors: client-side messages for
# stray text outside a statement do not fail the session. SQL*Plus reports
# these as SP2-0042; SQLcl reports the same class of error under a generic
# "Error report -" header with no numbered code at all (confirmed against a
# real SQLcl session). ORA-/PLS- lines that the client merely prints without
# failing are caught the same way. A clean build log contains none of these
# markers, so any hit fails the build before the artifact is assembled.
echo "Scanning build log for error markers..."
# Process substitution is asynchronous. Close both pipe writers before
# waiting so even a buffered final SQL client diagnostic reaches the scan.
exec >&3 2>&4
if ! wait "$log_pid"; then
    echo "Error: could not write build log" >&2
    exit 1
fi
if grep -n -E '(ORA|PLS|SP2)-[0-9]+|Error report -' "$_LOG_FILE"; then
    echo "Error: build log contains error markers (see matches above)"
    exit 1
elif [[ $? != 1 || ! -s "$_LOG_FILE" ]]; then
    echo "Error: cannot verify build log" >&2
    exit 1
fi
start_log


# ─── Phase 4: Finalize — only reached on full success ─────────────────────────

#Copy "other" scripts
cp -f ../source/install/create_user.sql "$RELEASE_FOLDER"

#Copy Scripts
cp -r ../source/scripts "$RELEASE_FOLDER"

#Copy main package files for developers to review
cp -f ../source/packages/logger.pks "$RELEASE_FOLDER"
cp -f ../source/packages/logger.pkb "$RELEASE_FOLDER"
cp -f ../source/packages/logger_buffer.pks "$RELEASE_FOLDER"
cp -f ../source/packages/logger_buffer.pkb "$RELEASE_FOLDER"

# Keep relative documentation links usable offline. Ship the test guide
# only, never the source fixture, credentials or integration runners.
cp ../README.md ../CHANGELOG.md ../CONTRIBUTING.md ../LICENSE "$RELEASE_FOLDER/"
cp -R ../docs "$RELEASE_FOLDER/"
mkdir "$RELEASE_FOLDER/tests"
cp ../tests/README.md "$RELEASE_FOLDER/tests/"
printf '%s\n' "$VERSION_NUMBER" > "$RELEASE_FOLDER/VERSION"

chmod 644 "$RELEASE_FOLDER"/*.*

#Version substitution on standalone logger.pks (developer reference copy)
substitute_version "$RELEASE_FOLDER/logger.pks"

cd "$RELEASE_FOLDER"
zip -r "logger_$VERSION_NUMBER.zip" .
cd "$START_DIR"

# mv would move into an existing directory.
exists() { [[ -e "$1" || -L "$1" ]]; }

if [ -n "$OUTPUT_DIR" ]; then
  output_digest "$RELEASE_FOLDER" >"$RELEASE_FOLDER/.logger-build"
  mkdir -p "$(dirname "$OUTPUT_DIR")"
  # Move aside before verifying again. Only delete the verified private copy.
  staging=$(mktemp -d "$OUTPUT_DIR.stage.XXXXXX")
  mv "$RELEASE_FOLDER" "$staging/new"
  if exists "$OUTPUT_DIR"; then
    mv "$OUTPUT_DIR" "$staging/old"
  fi
  if ! check_output_dir "$staging/old" || exists "$OUTPUT_DIR" || ! mv "$staging/new" "$OUTPUT_DIR"; then
    echo "Cannot publish $OUTPUT_DIR. Recovery directory: $staging" >&2
    if exists "$staging/old" && ! exists "$OUTPUT_DIR"; then
      mv "$staging/old" "$OUTPUT_DIR"
    fi
    exit 1
  fi
  rm -rf "$staging"
  echo "Release folder: $OUTPUT_DIR"
fi

FINAL_RELEASE_DIR="${OUTPUT_DIR:-$RELEASE_FOLDER}"
mkdir -p "$(dirname "$OUTPUT_ZIP")"
zip_tmp=$(mktemp "$OUTPUT_ZIP.tmp.XXXXXX")
cp -p "$FINAL_RELEASE_DIR/logger_$VERSION_NUMBER.zip" "$zip_tmp"
if [[ -d "$OUTPUT_ZIP" ]]; then
  rm -f "$zip_tmp"
  echo "Error: $OUTPUT_ZIP is a directory" >&2
  exit 1
fi
mv -f "$zip_tmp" "$OUTPUT_ZIP"
echo "Artifact: $OUTPUT_ZIP"

if [ -z "$OUTPUT_DIR" ]; then
  rm -rf "$RELEASE_FOLDER"
fi
exec >&3 2>&4
wait "$log_pid"

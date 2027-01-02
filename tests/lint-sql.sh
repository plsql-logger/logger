#!/usr/bin/env bash
# Check the PL/SQL sources for technical errors with ZPA. Needs Java 21,
# curl and unzip, but no database. Rules: tests/zpa-rules.json.
# Usage: tests/lint-sql.sh
set -euo pipefail

version=3.3.0
sha256=c2a05200df938ae2e92d531a8c679b86b00a8b391878df622b3984adee8ba995
url="https://github.com/felipebz/zpa-cli/releases/download/$version/zpa-cli-$version.zip"

cd "$(dirname "${BASH_SOURCE[0]}")/.."
archive="tests/cache/zpa-cli-$version.zip"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
die() { printf 'PL/SQL lint: %s\n' "$*" >&2; exit 1; }

# The start script of ZPA uses the same lookup.
java="${JAVA_HOME:+$JAVA_HOME/bin/}java"
found=$("$java" -version 2>&1 | sed -n 's/.* version "\([0-9]*\).*/\1/p' | head -1) || true
(( ${found:-0} >= 21 )) || die "Java 21 or newer required, found: ${found:-none}. Set JAVA_HOME or PATH."

valid() {
  local sum
  [[ -f $1 ]] || return 1
  if command -v sha256sum >/dev/null 2>&1; then sum=$(sha256sum "$1"); else sum=$(shasum -a 256 "$1"); fi
  [[ ${sum%% *} == "$sha256" ]]
}
if ! valid "$archive"; then
  curl -fsSL --retry 3 -o "$work/zpa.zip" "$url" || die "Download failed: $url"
  valid "$work/zpa.zip" || die "Checksum does not match: $url"
  mkdir -p "${archive%/*}"
  mv -f "$work/zpa.zip" "$archive"
fi
unzip -q "$archive" -d "$work"

zpa() { "$work/zpa-cli-$version/bin/zpa-cli" --config tests/zpa-rules.json --fail-on any "$@"; }

# ZPA ignores unknown rule names. Every enabled rule must find its error here.
zpa --sources tests/fixtures --files zpa_rules.sql >"$work/rules.log" 2>&1 && die 'No finding in zpa_rules.sql'
enabled=$(sed -n 's/^ *"\([A-Za-z]*\)": *"blocker".*/\1/p' tests/zpa-rules.json | sort)
reported=$(sed -n 's/.* zpa:\([A-Za-z]*\) .*/\1/p' "$work/rules.log" | sort -u)
if [[ -z $enabled || $enabled != "$reported" ]]; then
  cat "$work/rules.log" >&2
  die 'The enabled rules and the findings in zpa_rules.sql differ'
fi

# Include new files, but nothing that Git ignores. The excluded files contain
# SQL*Plus variables or placeholders of the build, which ZPA cannot parse.
files='' count=0
while IFS= read -r file; do
  [[ -f $file ]] || continue
  files="$files,${file#source/}"
  count=$((count + 1))
done < <(git ls-files --cached --others --exclude-standard -- source \
  ':!source/install' ':!source/scripts' ':!source/procedures/validate_logger.sql' | sort -u)
for file in packages/logger.pks packages/logger.pkb; do
  [[ -s source/$file && $files, == *",$file,"* ]] || die "Missing or empty: source/$file"
done

check() {
  local profile="$1" flags="$2"
  if ! zpa --sources source --files "${files#,}" --database-version 19 \
      --ccflags "no_op:false,logger_no_op_install:false,$flags" >"$work/check.log" 2>&1 ||
    ! grep -q " $count/$count source files have been analyzed" "$work/check.log"; then
    cat "$work/check.log" >&2
    die "Failed ($profile)"
  fi
  printf 'PL/SQL lint: %s files passed (%s)\n' "$count" "$profile"
}
# Without flags ZPA reports dead code in conditionally compiled branches.
check 'regular' 'apex:false,logger_plugin_error:false,logger_debug:false'
check 'APEX, plugin and debug' 'apex:true,logger_plugin_error:true,logger_debug:true'

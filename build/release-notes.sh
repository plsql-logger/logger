#!/usr/bin/env bash
# Print GitHub release notes for VERSION from its changelog section.
# Relative links point to the release tag. Wrapped lines are joined because
# GitHub shows every line break in a release description.
set -euo pipefail
url=${1:?Pass the repository URL, for example https://github.com/plsql-logger/logger}
cd "$(dirname "$0")/.."
version=$(<VERSION)
awk -v version="$version" -v base="${url%/}/blob/v$version/" '
  function flush(  out, target) {
    if (text == "") return
    while (match(text, /\]\([^)]+\)/)) {
      target = substr(text, RSTART + 2, RLENGTH - 3)
      if (target ~ /^#/) target = base "CHANGELOG.md" target
      else if (target !~ /^(https?:\/\/|mailto:)/) target = base target
      out = out substr(text, 1, RSTART + 1) target ")"
      text = substr(text, RSTART + RLENGTH)
    }
    print out text
    text = ""
  }
  /^[[:space:]]*```/ && found { flush(); code = !code; print; next }
  code { print; next }
  /^## / { if (found) exit; if ($0 == "## " version) found = 1; next }
  !found { next }
  /^[[:space:]]*$/ { flush(); if (started) print ""; next }
  { started = 1 }
  /^(#|\|)/ || /^[[:space:]]*([-*+]|[0-9]+\.)[[:space:]]/ { flush(); text = $0; if (/^(#|\|)/) flush(); next }
  text != "" { sub(/^[[:space:]]+/, ""); text = text " " $0; next }
  { text = $0 }
  END {
    flush()
    if (!started) { print "No changelog entry for " version > "/dev/stderr"; exit 1 }
  }
' CHANGELOG.md
printf '\nDownload `logger_%s.zip` below to install or upgrade. [Installation](%s) · [Upgrade](%s) · [Full changelog](%s)\n' \
  "$version" "${url%/}/blob/v$version/docs/installation.md" "${url%/}/blob/v$version/docs/upgrade.md" "${url%/}/blob/v$version/CHANGELOG.md"

#!/usr/bin/env bash
# Checks one title per file and tagged code fences. Heuristic for relative inline links and simple heading anchors. It does
# not parse reference links, nested parentheses or full Markdown syntax.
set -euo pipefail
cd "${1:?Pass the unpacked Logger release directory}"
root=$PWD
for file in README.md CHANGELOG.md CONTRIBUTING.md LICENSE VERSION tests/README.md docs/README.md; do
  [[ -s $file ]] || { echo "Missing release file: $file" >&2; exit 1; }
done
shopt -s globstar
for file in **/*.md; do
  awk '
    /^[[:space:]]*```/ { code=!code; if (code && $0 ~ /```[[:space:]]*$/) bad="untagged code fence"; next }
    !code && /^# / { titles++ }
    END { if (titles!=1) bad=titles+0 " titles"; if (bad) { print FILENAME ": " bad; exit 1 } }
  ' "$file" >&2
  while IFS= read -r link; do
    case $link in http://*|https://*|mailto:*) continue ;; esac
    rel=${link%%#*}
    if [[ -z $rel ]]; then target="$root/$file"
    else target=$(realpath -m -- "$(dirname "$file")/$rel"); fi
    if [[ $target != "$root/"* || ! -e $target ]]; then
      echo "$file: missing or external target $link" >&2
      exit 1
    fi
    if [[ $link == *#* ]]; then
      awk -v anchor="${link#*#}" '
        /^#+ / {
          sub(/^#+ /, ""); heading=tolower($0)
          gsub(/[^a-z0-9_ -]/, "", heading); gsub(/ /, "-", heading)
          if (heading==anchor) found=1
        }
        END { exit !found }
      ' "$target" || { echo "$file: missing heading $link" >&2; exit 1; }
    fi
  done < <(awk '{
    while (match($0, /\]\([^)]+\)/)) {
      print substr($0, RSTART+2, RLENGTH-3)
      $0=substr($0, RSTART+RLENGTH)
    }
  }' "$file")
done
echo 'Offline documentation links passed'

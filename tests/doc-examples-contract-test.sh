#!/usr/bin/env bash
# Failures here must never touch a real checkout or database.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
mkdir tests docs
cp "$repo/tests/doc-examples.sh" tests/
cp "$repo/docs/"{logger-api,best-practices,plugins}.md docs/
for role in writer reader plugin owner; do
  tests/doc-examples.sh "$role" --output "$role.sql"
  tests/doc-examples.sh "$role" | cmp - "$role.sql"
  grep -q '^prompt docs/' "$role.sql"
done
grep -q '^exec logger.purge_all' owner.sql
if grep -q '^exec logger.purge_all' writer.sql reader.sql plugin.sql; then exit 1; fi

# A malformed final block follows otherwise complete, executable examples.
cp writer.sql expected.sql
for broken in 'not a fence' '```sql'; do
  cp "$repo/docs/best-practices.md" docs/
  printf '\n**Writer**\n\n%s\nexec logger.log(1)\n' "$broken" >>docs/best-practices.md
  if tests/doc-examples.sh writer >partial.sql || [[ -s partial.sql ]]; then exit 1; fi
  if tests/doc-examples.sh writer --output writer.sql; then exit 1; fi
  cmp expected.sql writer.sql
  if compgen -G 'writer.sql.tmp.*' >/dev/null; then exit 1; fi
done

cat >plugin.log <<'LOG'
docs/plugins.md:1
docs/plugins.md:2
docs/plugins.md:3
In Plugin
p_rec.id: 23
Text: hello
docs/plugins.md:4
In Plugin
docs/plugins.md:5
In Plugin
docs/plugins.md:6
LOG
check_plugin() { awk -f "$repo/tests/check-doc-plugin.awk" "$1"; }
check_plugin plugin.log
for mutation in '/Text: hello/d' 's/id: 23/id: 0/' 's/Text: hello/Text: wrong/' '/^In Plugin$/d' '8d;10p'; do
  sed "$mutation" plugin.log >bad.log
  if check_plugin bad.log >/dev/null 2>&1; then exit 1; fi
done
echo 'Documentation extraction and output checks passed'

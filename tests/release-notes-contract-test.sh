#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
mkdir "$root/build"
cp "$repo/build/release-notes.sh" "$root/build/"
echo 27.9.1 >"$root/VERSION"
cat >"$root/CHANGELOG.md" <<'MD'
# Changelog

## 27.9.10

Newer entry.

## 27.9.1

See the [upgrade
guide](docs/upgrade.md#steps) and
[notes](#older-notes).

### Fixed

Keep `[a](url)` and ``a ` [b](#raw)``, but link [guide](docs/guide.md).

- First [issue](https://example.com/1)
  continues here.
- Second

| A | B |
|---|---|
| 1 | 2 |

```sql
-- [raw](docs/raw.md)
select 1
  from dual;
```

## 27.9.0

Older entry.
MD
cat >"$root/expected" <<'MD'
See the [upgrade guide](https://example.com/logger/blob/v27.9.1/docs/upgrade.md#steps) and [notes](https://example.com/logger/blob/v27.9.1/CHANGELOG.md#older-notes).

### Fixed

Keep `[a](url)` and ``a ` [b](#raw)``, but link [guide](https://example.com/logger/blob/v27.9.1/docs/guide.md).

- First [issue](https://example.com/1) continues here.
- Second

| A | B |
|---|---|
| 1 | 2 |

```sql
-- [raw](docs/raw.md)
select 1
  from dual;
```
MD
"$root/build/release-notes.sh" https://example.com/logger >"$root/notes"
head -n "$(wc -l <"$root/expected")" "$root/notes" | diff "$root/expected" -
grep -Fq 'Download `logger_27.9.1.zip`' "$root/notes"
if grep -Eq 'Newer entry|Older entry' "$root/notes"; then exit 1; fi
# Neither a missing nor an empty entry may produce a draft.
for version in 27.9.2 27.9.3; do
  echo "$version" >"$root/VERSION"
  printf '\n## 27.9.3\n\n' >>"$root/CHANGELOG.md"
  if "$root/build/release-notes.sh" https://example.com/logger >/dev/null 2>&1; then exit 1; fi
done
# A fenced example can be the entire entry.
echo 27.9.4 >"$root/VERSION"
cat >"$root/CHANGELOG.md" <<'MD'
## 27.9.4

```sql
select 1 from dual;
```
MD
"$root/build/release-notes.sh" https://example.com/logger >"$root/notes"
grep -Fxq 'select 1 from dual;' "$root/notes"
# An empty fence alone is still an empty entry.
sed -i 's/^select 1 from dual;$/   /' "$root/CHANGELOG.md"
if "$root/build/release-notes.sh" https://example.com/logger >/dev/null 2>&1; then exit 1; fi
# The current entry must work before anyone tags it.
if grep -Fxq "## $(<"$repo/VERSION")" "$repo/CHANGELOG.md"; then
  "$repo/build/release-notes.sh" https://example.com/logger >/dev/null
fi
echo 'Release notes contract test passed'

#!/usr/bin/env bash
# The PL/SQL lint must never pass without a complete analysis. No Java,
# no network: java, curl and ZPA itself are replaced.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
version=$(sed -n 's/^version=//p' "$repo/tests/lint-sql.sh")
[[ -n $version ]] || { echo 'No ZPA version in lint-sql.sh'; exit 1; }
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/bin" "$root/repo/tests" "$root/zpa-cli-$version/bin"
cp -R "$repo/source" "$root/repo/"
cp -R "$repo/tests/fixtures" "$repo/tests/zpa-rules.json" "$root/repo/tests/"
cp "$repo/Makefile" "$repo/.gitignore" "$root/repo/"
export MOCK="$root"

cat >"$root/zpa-cli-$version/bin/zpa-cli" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$MOCK/calls"
if [[ $* == *zpa_rules.sql* ]]; then
  sed -n 's/^ *"\([A-Za-z]*\)": *"blocker".*/1:1 BLOCKER zpa:\1 found/p' "$MOCK/repo/tests/zpa-rules.json" | grep -v "${LOST_RULE:-none}"
  exit 1
fi
files="$*"; files=${files#*--files }; files=${files%% *}
n=$(tr ',' '\n' <<<"$files" | wc -l | tr -d ' ')
echo "00:00:00 INFO: ${ANALYZED:-$n}/$n source files have been analyzed"
if [[ -n ${FAIL_FLAG:-} && $* == *"$FAIL_FLAG"* ]]; then echo 'mock finding'; exit 1; fi
EOF
cat >"$root/bin/java" <<'EOF'
#!/usr/bin/env bash
[[ -n ${JAVA_VERSION:-21.0.9} ]] && echo "openjdk version \"${JAVA_VERSION:-21.0.9}\"" >&2
EOF
cat >"$root/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo download >>"$MOCK/downloads"
[[ -z ${CURL_FAILS:-} ]] || exit 22
while [[ $1 != -o ]]; do shift; done
cp "$MOCK/${SERVED:-zpa.zip}" "$2"
EOF
chmod +x "$root"/bin/* "$root/zpa-cli-$version/bin/zpa-cli"
(cd "$root" && zip -qr zpa.zip zpa-cli-$version)
echo broken >"$root/broken.zip"
if command -v sha256sum >/dev/null; then sum=$(sha256sum "$root/zpa.zip"); else sum=$(shasum -a 256 "$root/zpa.zip"); fi
sed "s/^sha256=.*/sha256=${sum%% *}/" "$repo/tests/lint-sql.sh" >"$root/repo/tests/lint-sql.sh"
chmod +x "$root/repo/tests/lint-sql.sh"

cd "$root/repo"
git init -q .
export PATH="$root/bin:$PATH"
unset JAVA_HOME
expect_failure() {
  local message="$1"; shift
  if env "$@" tests/lint-sql.sh >"$root/log" 2>&1 || ! grep -Fq "$message" "$root/log"; then
    cat "$root/log"; echo "Expected failure: $message ($*)"; exit 1
  fi
}
expect_failure 'Java 21 or newer required, found: 17' JAVA_VERSION=17.0.12
expect_failure 'Java 21 or newer required, found: 1.' JAVA_VERSION=1.8.0_402
expect_failure 'Java 21 or newer required, found: none' JAVA_HOME="$root/nowhere"
expect_failure 'Download failed' CURL_FAILS=1
expect_failure 'Checksum does not match' SERVED=broken.zip
[[ ! -e tests/cache ]]

: >"$root/downloads"
tests/lint-sql.sh >"$root/log"
tests/lint-sql.sh >"$root/log"
[[ $(wc -l <"$root/downloads") -eq 1 ]]
echo damaged >tests/cache/zpa-cli-$version.zip
tests/lint-sql.sh >"$root/log"
[[ $(wc -l <"$root/downloads") -eq 2 ]]

# New files count, ignored files and build templates do not.
echo 'begin null; end;' >source/packages/new_package.pkb
echo 'begin null; end;' >source/packages/logger_no_op.pkb
: >"$root/calls"
tests/lint-sql.sh >"$root/log"
grep -q 'packages/new_package.pkb' "$root/calls"
if grep -Eq 'logger_no_op.pkb|validate_logger|install/|scripts/' "$root/calls"; then cat "$root/calls"; exit 1; fi

expect_failure 'Failed (regular)' FAIL_FLAG=logger_debug:false
expect_failure 'Failed (APEX, plugin and debug)' FAIL_FLAG=logger_debug:true
expect_failure 'Failed (regular)' ANALYZED=1
expect_failure 'findings in zpa_rules.sql differ' LOST_RULE=DeadCode
if FAIL_FLAG=logger_debug:true make lint-sql >"$root/log" 2>&1; then echo 'make hides a failed lint'; exit 1; fi
for file in logger.pks logger.pkb; do
  mv "source/packages/$file" "$root/saved"
  expect_failure "Missing or empty: source/packages/$file" A=b
  : >"source/packages/$file"
  expect_failure "Missing or empty: source/packages/$file" A=b
  mv "$root/saved" "source/packages/$file"
done
tests/lint-sql.sh >"$root/log"
echo 'PL/SQL lint contract test passed'

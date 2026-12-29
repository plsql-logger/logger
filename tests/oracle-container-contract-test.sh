#!/usr/bin/env bash
# Verify lifecycle and failure cleanup without Oracle downloads or Podman.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/lib/oracle_container.sh"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/state"
export CONTAINER_TEST_STATE="$TEST_ROOT/state"
export PATH="$TEST_ROOT/bin:$PATH"
printf 'Logger_Test_1' > "$TEST_ROOT/password"
cat > "$TEST_ROOT/bin/podman" <<'PY'
#!/usr/bin/env python3
import json, os, pathlib, sys
root = pathlib.Path(os.environ['CONTAINER_TEST_STATE'])
a = sys.argv[1:]
with (root/'calls').open('a') as f: f.write(json.dumps(a)+'\n')
container = root/'container'
if a[:2] == ['container', 'exists']: sys.exit(0 if container.exists() else 1)
if a[0] == 'inspect':
    d = json.loads(container.read_text()); fmt = a[2]
    if '.Id' in fmt: print('cid',d['provider'])
    elif 'State.Running' in fmt: print(d['running'])
    elif 'Config.Image' in fmt: print(d['image'])
    elif 'logger.port' in fmt: print(d['port'])
    else: print(d['provider'])
elif a[0] == 'secret':
    if a[1] == 'exists': sys.exit(0 if (root/a[2]).exists() else 1)
    if a[1] == 'inspect':
        print('id-'+a[-1],a[-1],(root/a[-1]).read_text())
    if a[1] == 'create':
        s=root/a[-2]
        if (root/'fail-wallet-secret').exists() and s.name.endswith('wallet-password'):
            s.write_text('other')
            sys.exit(1)
        assert not s.exists()
        s.write_text(a[3].split('=')[1])
        print('id-'+s.name)
    if a[1] == 'rm':
        assert a[2].startswith('id-')
        (root/a[2][3:]).unlink()
elif a[0] == 'rm':
    assert a[-1]=='cid'
    container.unlink()
elif a[0] == 'run':
    failed = (root/'fail-run').exists()
    pathlib.Path(a[a.index('--cidfile')+1]).write_text('cid')
    if not failed: print('cid')
    labels = [a[i+1] for i,x in enumerate(a) if x == '--label']
    d = dict(x.split('=',1) for x in labels)
    container.write_text(json.dumps({'provider':d['dev.rdtbk.logger.database'],
      'port':d['dev.rdtbk.logger.port'], 'image':a[-1], 'running':'true'}))
    if failed: sys.exit(1)
elif a[0] == 'logs': print('DATABASE IS READY TO USE')
elif a[0] == 'exec': sys.exit(1 if (root/'fail-sql').exists() else 0)
else: sys.exit('Unexpected Podman command: '+repr(a))
PY
chmod +x "$TEST_ROOT/bin/podman"
cat > "$TEST_ROOT/bin/curl" <<'SH'
#!/usr/bin/env bash
exit 0
SH
cp "$TEST_ROOT/bin/curl" "$TEST_ROOT/bin/openssl"
chmod +x "$TEST_ROOT/bin/curl" "$TEST_ROOT/bin/openssl"

start_free() { oracle_container free start --instance contract --port 15251 --oracle-password-file "$TEST_ROOT/password" "$@"; }
expect_failure() { if "$@" >"$TEST_ROOT/error" 2>&1; then printf 'Expected failure: %s\n' "$*" >&2; exit 1; fi; }
foreign="$TEST_ROOT/state/plsql-logger-free-contract-oracle-pwd"
touch "$foreign"
expect_failure start_free
expect_failure oracle_container free rm --instance contract
test -f "$foreign"
rm "$foreign"
start_free --started-file "$TEST_ROOT/started" > /dev/null
test -f "$TEST_ROOT/started"
oracle_container free wait --instance contract >/dev/null
start_free >"$TEST_ROOT/reuse"
grep -q 'already running' "$TEST_ROOT/reuse"
expect_failure env LOGGER_FREE_IMAGE=another-image bash -c '. "$1"; oracle_container free start --instance contract --port 15251 --oracle-password-file "$2"' _ "$SCRIPT_DIR/lib/oracle_container.sh" "$TEST_ROOT/password"
expect_failure oracle_container free start --instance contract --port 15252 --oracle-password-file "$TEST_ROOT/password"
expect_failure oracle_container free start --instance contract --port 70000 --oracle-password-file "$TEST_ROOT/password" --replace
# Invalid replacement input must preserve the existing database.
test -f "$TEST_ROOT/state/container"
expect_failure oracle_container free start --instance contract --oracle-password-file "$TEST_ROOT/missing" --replace
test -f "$TEST_ROOT/state/container"
# Reuse a stopped container must fail; default replacement recovers it.
python3 - "$TEST_ROOT/state/container" <<'PYCODE'
import json,sys
p=sys.argv[1]; d=json.load(open(p)); d['running']='false'; json.dump(d,open(p,'w'))
PYCODE
expect_failure start_free
expect_failure oracle_container free wait --instance contract
echo unrelated >"$foreign"
expect_failure start_free --replace
test -f "$TEST_ROOT/state/container"
echo -n free >"$foreign"
start_free --replace >/dev/null
oracle_container free rm --instance contract
test ! -f "$TEST_ROOT/state/container"
test ! -f "$TEST_ROOT/state/plsql-logger-free-contract-oracle-pwd"
# A failed run must roll back secrets even with --keep-container in a caller.
touch "$TEST_ROOT/state/fail-run"
expect_failure start_free
test ! -f "$TEST_ROOT/state/plsql-logger-free-contract-oracle-pwd"
test ! -f "$TEST_ROOT/state/container"
rm "$TEST_ROOT/state/fail-run"
start_free >/dev/null
touch "$TEST_ROOT/state/fail-sql"
LOGGER_CONTAINER_WAIT_TIMEOUT=1 expect_failure oracle_container free wait --instance contract
rm "$TEST_ROOT/state/fail-sql"
# Refuse replacement and removal of an unrelated container.
python3 - "$TEST_ROOT/state/container" <<'PY'
import json,sys
p=sys.argv[1]; d=json.load(open(p)); d['provider']='unrelated'; json.dump(d,open(p,'w'))
PY
expect_failure start_free --replace
expect_failure oracle_container free rm --instance contract
test -f "$TEST_ROOT/state/container"
rm "$TEST_ROOT/state/container"
oracle_container free rm --instance contract
touch "$TEST_ROOT/state/fail-wallet-secret"
expect_failure oracle_container adb-free start --instance contract --admin-password-file "$TEST_ROOT/password" --wallet-password-file "$TEST_ROOT/password"
test ! -f "$TEST_ROOT/state/plsql-logger-adb-free-contract-admin-password"
test ! -f "$TEST_ROOT/state/container"
grep -q other "$TEST_ROOT/state/plsql-logger-adb-free-contract-wallet-password"
rm "$TEST_ROOT/state/fail-wallet-secret" "$TEST_ROOT/state/plsql-logger-adb-free-contract-wallet-password"
expect_failure oracle_container adb-free start --instance contract --sql-tls-port 1522 --admin-password-file "$TEST_ROOT/password" --wallet-password-file "$TEST_ROOT/password"
oracle_container adb-free start --instance contract --sql-tls-port 15252 --mtls-port 15253 --https-port 15254 --mongo-port 15255 \
  --admin-password-file "$TEST_ROOT/password" --wallet-password-file "$TEST_ROOT/password" >/dev/null
oracle_container adb-free wait --instance contract >/dev/null
oracle_container adb-free rm --instance contract
python3 - "$TEST_ROOT/state/calls" <<'PY'
import json,sys
calls=[json.loads(x) for x in open(sys.argv[1])]
free=[a for a in calls if a[0]=='run' and a[-1].endswith('/free:latest')]
adb=[a for a in calls if a[0]=='run' and a[-1].endswith('/adb-free:latest-26ai')]
assert len(free)==4 # fresh, replacement, failed run, fresh readiness failure
assert len(adb)==1
assert '127.0.0.1:15251:1521' in free[0]
assert 'plsql-logger-free-contract-oracle-pwd,target=oracle_pwd' in free[0]
assert 'SYS_ADMIN' in adb[0] and '/dev/fuse' in adb[0]
assert '127.0.0.1:15252:1522' in adb[0] and '127.0.0.1:15253:1522' in adb[0]
assert 'plsql-logger-adb-free-contract-admin-password,type=env,target=ADMIN_PASSWORD' in adb[0]
assert 'plsql-logger-adb-free-contract-wallet-password,type=env,target=WALLET_PASSWORD' in adb[0]
assert any(a[0]=='rm' and '--volumes' in a for a in calls)
assert any(a[0]=='exec' and 'whenever sqlerror exit failure' in a[-1] for a in calls)
PY
printf 'Oracle container contract test passed\n'

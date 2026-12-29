[![](assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](README.md)

# Optional container test workflows

Logger's build and test core accepts an existing Oracle database connection:

```bash
build/build.sh --connect "user/password@host/service"
tests/run-tests.sh --admin-connect "sys/password@host/service as sysdba"
```

The `*-fresh` wrappers preserve disposable-database convenience using Oracle's
own container images directly with Podman.

## Images and host tools

| Database | Default image | Override |
| --- | --- | --- |
| Oracle Free baseline, build, performance | `container-registry.oracle.com/database/free:latest` | `LOGGER_FREE_IMAGE` |
| Oracle ADB Free with APEX/ORDS | `container-registry.oracle.com/database/adb-free:latest-26ai` | `LOGGER_ADB_FREE_IMAGE` |

Podman pulls a missing image automatically and reuses a local image otherwise. For reproducible runs,
set the overrides to a specific Oracle release tag or digest. Updating a local
`latest` image is explicit (`podman pull`).

The host needs Podman and a real Oracle SQL client (`sql`/SQLcl or `sqlplus`),
plus the normal build/test tools documented in `tests/README.md` and
`build/README.md`. ADB readiness also uses `curl`, `openssl`, and `timeout`.
ADB Free requires `/dev/fuse` and `SYS_ADMIN`, as in Oracle's documented launch
command; Oracle specifies at least four CPUs and 8 GiB memory for that image.
See [Oracle ADB Free documentation](https://github.com/oracle/adb-free) and
[Oracle Free container documentation](https://github.com/oracle/docker-images/tree/main/OracleDatabase/SingleInstance).

The shared `tests/lib/oracle_container.sh` handles only the lifecycle needed by
these wrappers. Ports bind to `127.0.0.1`. Passwords are supplied using Podman
secrets. Free readiness includes a real SQL query in `FREEPDB1`; ADB checks
ORDS/TLS followed by a real host SQL connection with its extracted wallet.
Set `LOGGER_CONTAINER_WAIT_TIMEOUT` to change the boot timeout (default: 1800
seconds). A failed readiness probe aborts the run.

## Integration matrix

```bash
tests/run-tests-fresh.sh
tests/run-tests-fresh.sh --reuse-existing --prefix LGLOCAL
tests/run-tests-fresh.sh --adb
tests/run-tests-fresh.sh --full-matrix
```

The default starts only Oracle Free. Use `--adb` for ADB Free alone or
`--full-matrix` for both in parallel with a shared artifact. The full matrix
runs upgrade A and restricted fresh install B in parallel on each database.

The baseline SQL port is 15210. ADB uses host ports 15211–15214 for SQL, mTLS,
HTTPS, and Mongo. Both ADB SQL host ports map to container port 1522, using the image's TLS listener. Its wallet is copied from
`/u01/app/oracle/wallets/tls_wallet` and `TNS_ADMIN` is scoped to ADB calls.

## Build and performance

```bash
build/build-fresh.sh
build/build-fresh.sh --reuse-existing
tests/run-performance-tests-fresh.sh
tests/run-performance-tests-fresh.sh --reuse-existing --prefix LGPLOCAL
```

Build uses port 15240; performance uses 15220. Both accept `--port`.
The container build regression suite uses an isolated instance and port 15250:

```bash
tests/run-build-tests.sh
tests/run-build-tests.sh --keep-env
```

## Reuse and cleanup

Without `--reuse-existing`, the same Logger instance is replaced with a fresh
database, whether its container is running or stopped. Reuse requires a running
container with the expected image and SQL port and implies `--keep-container`.
For tests/performance, pass the same explicit `--prefix` across runs to select
the same instance. Build has a fixed instance name.

Containers use the `plsql-logger-<provider>-<instance>` naming scheme and a Logger
ownership label; unrelated containers are never replaced.
Normal cleanup checks the container and all provider-specific secret labels
before removing anything. An unlabelled secret from an older run blocks
replacement even if the container is gone. Inspect ownership manually or
choose a new instance name. A failed start cleans up only IDs created by
that invocation. The image runner also checks its volume's run label.
`--keep-container` keeps them for reuse; `--keep-env` also preserves test database
objects. No named persistent database volume is created by these wrappers.

The upgrade fixture is local. Performance tests use only the current build.
The standard runners do not download releases.

## Custom ready Free + APEX images

The independent `tests/run-tests-with-image.sh --result FILE` entrypoint remains
available for locally prepared Free images containing APEX. Its result JSON
must declare schema version 1, provider `free`, feature `apex`, an immutable
local image ID, secret `oracle_pwd`, data path `/opt/oracle/oradata`, and TCP
port 1521; `tests/lib/image_result.sh` validates that contract.

The standard APEX matrix uses Oracle's ready ADB Free image directly.

---

[← Documentation](README.md) · [Back to top](#optional-container-test-workflows)

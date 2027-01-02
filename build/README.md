[![](../docs/assets/mini.svg) **PL/SQL Logger**](../README.md) / [Documentation](../docs/README.md)

# Build guide

Assembles the release artifact, validates the installation, and generates the uninstall script.

To install Logger you do not need a build. Use the ZIP from
[GitHub Releases](https://github.com/plsql-logger/logger/releases).

## Requirements

- Linux, macOS or WSL with Bash 3.2 or newer and `zip`. macOS needs no Homebrew packages.
  The build is not tested in MSYS2, Git Bash or Cygwin.
- SQLcl (`sql`, needs Java) or SQL*Plus on the PATH. SQLcl is preferred, `SQL_CLI` forces one.
- An Oracle database with an empty schema that is used only for the build.

Without a database, [Oracle Database Free](https://container-registry.oracle.com/ords/ocr/ba/database/free)
runs as a container on Linux and on Macs with Intel or Apple silicon. `build-fresh.sh` starts one with Podman.

## Quick start

Create the schema once, connected as a DBA. Replace names, tablespaces and password:

```sql
@source/install/create_user.sql LOGGER_BUILD USERS TEMP "choose_a_password"
```

Then build from the repository root:

```bash
export LOGGER_CONNECT='logger_build/choose_a_password@//localhost:1521/FREEPDB1'
./build/build.sh
```

The ZIP is in `releases/`. The schema is empty again and can be reused.

## Usage

From the repository root, `make build` runs the build script with the
exported `LOGGER_CONNECT` connection. For custom options or without GNU
Make, invoke the script directly.

```bash
./build/build.sh --connect "$BUILD_CONNECT"
./build/build.sh --connect /@logger_build --output-zip /tmp/logger.zip
```

Use a dedicated empty schema with the installer privileges and quota. The
connection may use a wallet or `user/password@//host:port/service`. The
repository `VERSION` is the default. Override with `--version YY.N.patch` or
`-v`. The legacy positional invocation `build/build.sh [-v VERSION] CONNECTION [Y|N]`
is supported. Use `--output-dir PATH` for a dedicated expanded output
directory. Use a new or empty directory, or an unchanged previous build.
The hidden .logger-build checksum covers the expanded tree and stays out of
the ZIP. Symlinks and modified targets are rejected. This includes paths below
`/tmp` on macOS, use `/private/tmp` there. Keep the output ZIP outside this directory.

## What it does

1. Assembles `logger_install.sql` and `logger_no_op.sql` from the source files
2. Checks that the connected schema is empty before the first installation
3. Runs `logger_install.sql` and validates all objects compile successfully
4. Generates the no-op package body via `gen_no_op.sql` in the temporary build directory
5. Generates `uninstall_logger.sql` by querying installed `LOGGER%` objects
6. Runs uninstall, tests the no-op installation and removes it
7. Packages everything into the configured zip output path (default `releases/logger_VERSION.zip`)

## Output

```text
releases/
  logger_27.1.0.zip        always produced at the configured zip path
  27.1.0/                  only with INCLUDE_RELEASE_FOLDER=Y or --output-dir
    logger_install.sql
    logger_no_op.sql
    uninstall_logger.sql
    create_user.sql
    logger.pks / logger.pkb / logger_no_op.pkb   reference copies
    scripts/
    docs/
    ...
```

## GitHub release drafts

### Before tagging

Before the final matrix, change the changelog heading to `## 27.1.0`
for version 27.1.0 and finalize the introduction and README. Leave the
publication date to GitHub. Tag checks reject an unfinished heading or a
matching README notice that the version is still in preparation.

Keep one local reference ZIP from the final source tree. Use a fresh,
persistent directory under the ignored `releases/` directory. From the
repository root, with an empty build schema, run

```bash
(
  set -eu
  zip="logger_$(<VERSION).zip"
  mkdir -p releases
  candidate=$(mktemp -d "$PWD/releases/candidate.XXXXXXXX")
  echo "$candidate"
  mkdir "$candidate/local" "$candidate/draft"
  ./build/build.sh --connect "$BUILD_CONNECT" --output-zip "$candidate/local/$zip"
  cd "$candidate/local"
  sha256sum "$zip" > "$zip.sha256"
)
```

Record the printed path. Run the full matrix on this source tree.
Keep the reference ZIP unchanged and compare any independent matrix
builds with it by extracted content. Check that the release tag will
point to the tested tree.

### After tagging

Push the matching version tag (for example `v27.1.0`) only after making
the repository public. In `plsql-logger/logger`, the tag workflow tests
the expanded build on Oracle Free and compares it with its ZIP. A separate
job attaches that ZIP and its SHA-256 file to a draft. `build/release-notes.sh`
fills the draft with the changelog entry of this version and links to the tag.
Shorten and edit this text before publishing. Manual runs never
create drafts. If a draft or release already exists, the job stops.
Inspect incomplete drafts before retrying.

Download both attached files into the empty `draft/` directory. GitHub's
automatic source archives lack the assembled installers. Set `candidate`
to the absolute directory printed above. Run from the repository root.

```bash
(
  set -eu
  zip="logger_$(<VERSION).zip"
  for side in local draft; do
    (
      cd "${candidate:?}/$side"
      sha256sum "$zip" | cmp - "$zip.sha256"
      mkdir unpacked
      unzip -q "$zip" -d unpacked
    )
    cmp VERSION "$candidate/$side/unpacked/VERSION"
  done
  diff -qr "$candidate/local/unpacked" "$candidate/draft/unpacked"
)
```

Stop on any error or difference. ZIP timestamps may change the archive
digest while leaving all extracted files identical. Run upgrade compatibility
and Data Pump on both Enterprise Edition versions with the downloaded
draft ZIP. Include both the 3.1.1 fixture and the selected published ZIPs
in the [release checks](../tests/README.md#release-checks-on-an-existing-database)
using `--compat` and one `--upgrade-from` per ZIP. Compare the digest logged
inside each runner with the draft checksum. If either asset changes, repeat verification. Review the results
and notes before publishing manually.

## Notes

- Both build entrypoints can be run from any directory.
- `build-fresh.sh` starts Oracle's official Free image directly through Podman, then runs `build.sh` on the host. The host needs `podman` in addition to the [requirements](#requirements).
- Successful builds remove their schema objects. The build creates no application context. After failure inspect the disposable schema before retrying.
- `SQL_CONNECTION` can use a wallet: `/@//host:port/service`
- The build always assembles in a temp directory; `--output-zip` / `--output-dir` only control which final artifacts are kept.
- Source fragments contain no `WHENEVER SQLERROR` or unconditional `EXIT`.
  Scripts that users start directly, such as the generated installers,
  `create_user.sql` and the grant scripts, set their own error policy.
  Shell heredocs set `WHENEVER SQLERROR EXIT FAILURE`, include the scripts,
  and issue the final `EXIT` themselves.

---

[← Documentation](../docs/README.md) · [Back to top](#build-guide)

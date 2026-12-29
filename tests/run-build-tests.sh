#!/usr/bin/env bash
#
# tests/run-build-tests.sh
#
# Automated coverage for build/build-fresh.sh and build.sh using a container
# started directly from Oracle's image.
# Replaces the manual variant checklist: every build-fresh
# variant produces a full artifact, and all artifacts are extracted and
# diffed against each other — variants may only differ in *how* the build
# runs, never in *what* it produces. On top of the diff, each variant asserts
# the behavior a diff cannot see (kept-container message, container reuse,
# stopped-container recovery, failure cleanup).
#
# Variants:
#   B1  fresh container, --keep-container, --output-zip and --output-dir
#       (reference artifact)
#   B2  --reuse-existing: the same running container is recycled
#   B3  a container of the same instance exists but is stopped (e.g. left
#       over from an interrupted run); default (non-reuse) mode replaces it
#       and still succeeds; artifact lands in releases/
#   B4  failing build: stray text in a source file trips the error-marker
#       scan; the log survives on the host, the container does not
#
# The suite runs against a temporary copy of the repository and an isolated
# provider instance (BUILD_FRESH_INSTANCE), so the developer's warm build
# container, state file and releases/ are never touched. Needs podman, unzip
# (for the artifact diff), and the same real sql/sqlplus on PATH build.sh
# always required. Expect three full container builds, roughly 10-15
# minutes.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$SCRIPT_DIR/lib/harness.sh"
. "$SCRIPT_DIR/lib/oracle_container.sh"

PASS_COUNT=0
FAIL_COUNT=0
RESULTS=()

VERSION="$(<"$SCRIPT_DIR/../VERSION")"
# Isolated provider instance so a developer's own warm build container and
# its state are never touched.
TEST_INSTANCE="plsql-logger-build-test"
TEST_PORT=15250
KEEP_ENV=0

usage() {
  cat <<USAGE
Usage: tests/run-build-tests.sh [options]

Options:
  --keep-env   Keep the temporary repo copy and outputs for inspection.
  --help       Show this help text.
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --keep-env) KEEP_ENV=1; shift ;;
    --help) usage; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

command -v podman >/dev/null 2>&1 || die "Required command not found in PATH: podman"
command -v unzip  >/dev/null 2>&1 || die "Required command not found in PATH: unzip"

ENV_DIR="$SCRIPT_DIR/tmp/BT$(date '+%m%d%H%M%S')"
COPY_ROOT="$ENV_DIR/repo"
OUT_DIR="$ENV_DIR/out"
mkdir -p "$COPY_ROOT" "$OUT_DIR"

cleanup() {
  oracle_container free rm --instance "$TEST_INSTANCE" --port "$TEST_PORT" >/dev/null 2>&1 || true
  if [ "$KEEP_ENV" -eq 1 ]; then
    printf 'Environment kept: %s\n' "$ENV_DIR"
  else
    rm -rf "$ENV_DIR"
  fi
}
trap cleanup EXIT

# A leftover container from an aborted earlier suite run would distort the
# fresh-build variants.
oracle_container free rm --instance "$TEST_INSTANCE" --port "$TEST_PORT" >/dev/null 2>&1 || true

log "Copying repository to $COPY_ROOT..."
tar -C "$REPO_ROOT" \
  --exclude=.git \
  --exclude=releases \
  --exclude=build/logs \
  --exclude=build/tmp \
  --exclude=tests/tmp \
  --exclude=tests/cache \
  --exclude=tests/logs \
  -cf - . | tar -xf - -C "$COPY_ROOT"

# Runs the copied build-fresh.sh with the isolated provider instance,
# streaming the output and capturing it for assertions. Sets RUN_RC instead
# of returning so set -e
# stays out of the way.
RUN_RC=0
run_build() {
  local out="$1"
  shift
  set +e
  env BUILD_FRESH_INSTANCE="$TEST_INSTANCE" \
    "$COPY_ROOT/build/build-fresh.sh" --version "$VERSION" --port "$TEST_PORT" "$@" 2>&1 | tee "$out"
  RUN_RC="${PIPESTATUS[0]}"
  set -e
}

# The resolved Logger container name via the
# provider's own metadata (%q-quoted KEY=value lines), not a naming
# convention this suite assumes.
test_container_name() {
  local metadata
  metadata="$(oracle_container free metadata --instance "$TEST_INSTANCE" --port "$TEST_PORT" 2>/dev/null)" || return 0
  local ORACLE_CONTAINER_NAME=""
  eval "$metadata"
  printf '%s' "$ORACLE_CONTAINER_NAME"
}

# ─── B1: fresh build, kept container, custom output paths ────────────────────

hr
log "B1: fresh build with --keep-container, --output-zip, --output-dir"
run_build "$OUT_DIR/b1.log" --keep-container \
  --output-zip "$OUT_DIR/b1.zip" --output-dir "$OUT_DIR/b1-expanded"

if [ "$RUN_RC" -eq 0 ]; then pass "B1 build succeeds"; else fail "B1 build succeeds (rc=$RUN_RC)"; fi
if [ -f "$OUT_DIR/b1.zip" ]; then pass "B1 zip at custom --output-zip path"; else fail "B1 zip at custom --output-zip path"; fi
if [ -f "$OUT_DIR/b1-expanded/logger_install.sql" ]; then pass "B1 expanded folder at custom --output-dir path"; else fail "B1 expanded folder at custom --output-dir path"; fi
if [ ! -e "$COPY_ROOT/releases/logger_$VERSION.zip" ]; then pass "B1 leaves releases/ untouched when output is redirected"; else fail "B1 leaves releases/ untouched when output is redirected"; fi
if grep -qE 'kept running: .+ \(port [0-9]+\)' "$OUT_DIR/b1.log"; then pass "B1 kept-container message names a numeric port"; else fail "B1 kept-container message names a numeric port"; fi
B1_NAME="$(test_container_name)"
if [ -n "$B1_NAME" ] && podman inspect "$B1_NAME" >/dev/null 2>&1; then pass "B1 container is still present"; else fail "B1 container is still present"; fi

# ─── B2: --reuse-existing recycles the same container ─────────────────────────

hr
log "B2: --reuse-existing recycles the container"
B1_ID="$(podman inspect -f '{{.Id}}' "$B1_NAME" 2>/dev/null || true)"
run_build "$OUT_DIR/b2.log" --reuse-existing --output-zip "$OUT_DIR/b2.zip"

if [ "$RUN_RC" -eq 0 ]; then pass "B2 build succeeds"; else fail "B2 build succeeds (rc=$RUN_RC)"; fi
B2_NAME="$(test_container_name)"
B2_ID="$(podman inspect -f '{{.Id}}' "$B2_NAME" 2>/dev/null || true)"
if [ -n "$B1_ID" ] && [ "$B1_ID" = "$B2_ID" ]; then pass "B2 reuses the same container"; else fail "B2 reuses the same container"; fi
if grep -q '\[oracle-container/free\] Container .* is already running' "$OUT_DIR/b2.log"; then pass "B2 reports the reuse"; else fail "B2 reports the reuse"; fi

# ─── B3: a stopped same-name container is replaced in default (non-reuse) mode ─

hr
log "B3: default mode replaces a stopped container of the same instance"
# Simulates a container left behind in a stopped state (e.g. an interrupted
# earlier run) — not something this suite's own runs produce (cleanup always
# force-removes), but external state build-fresh.sh must still tolerate.
podman stop "$B2_NAME" >/dev/null
run_build "$OUT_DIR/b3.log"

if [ "$RUN_RC" -eq 0 ]; then pass "B3 build succeeds"; else fail "B3 build succeeds (rc=$RUN_RC)"; fi
# B3 doesn't pass --keep-container, so build-fresh.sh's own cleanup already
# removed this container by the time run_build returns -- the log line is
# the only evidence available (and sufficient: it only prints on the
# create-fresh path, never on the "already running" reuse path).
if grep -q '\[oracle-container/free\] Starting .* from ' "$OUT_DIR/b3.log"; then pass "B3 replaces the stopped container with a fresh one"; else fail "B3 replaces the stopped container with a fresh one"; fi
if [ -f "$COPY_ROOT/releases/logger_$VERSION.zip" ]; then pass "B3 default output lands in releases/"; else fail "B3 default output lands in releases/"; fi

# ─── B4: failing build — error-marker scan, log preserved, full cleanup ──────

hr
log "B4: failing build (stray text trips the error-marker scan)"
# Junk after the closing slash compiles fine -- SQL*Plus only warns with
# SP2-0042, SQLcl with a locale-dependent "Error report -"/"Fehlerbericht -"
# (build.sh forces LC_ALL=C so it's always the English form) -- so this
# exercises exactly the log scan that guards the artifact.
printf 'kaputt\n' >> "$COPY_ROOT/source/packages/logger.pks"
run_build "$OUT_DIR/b4.log" --output-zip "$OUT_DIR/b4.zip"
cp -f "$REPO_ROOT/source/packages/logger.pks" "$COPY_ROOT/source/packages/logger.pks"

if [ "$RUN_RC" -ne 0 ]; then pass "B4 build fails"; else fail "B4 build fails (rc=0)"; fi
if grep -q 'build log contains error markers' "$OUT_DIR/b4.log"; then pass "B4 error-marker scan aborts the build"; else fail "B4 error-marker scan aborts the build"; fi
if [ ! -e "$OUT_DIR/b4.zip" ]; then pass "B4 writes no artifact"; else fail "B4 writes no artifact"; fi
B4_HOST_LOG="$(grep -o 'Logging to .*' "$OUT_DIR/b4.log" | tail -1 | sed 's/^Logging to //')"
if [ -n "$B4_HOST_LOG" ] && [ -f "$B4_HOST_LOG" ] && grep -Eq 'SP2-[0-9]+|Error report -' "$B4_HOST_LOG"; then
  pass "B4 build log survives on the host and names the error marker"
else
  fail "B4 build log survives on the host and names the error marker"
fi
B4_NAME="$(test_container_name)"
if [ -n "$B4_NAME" ] && ! podman inspect "$B4_NAME" >/dev/null 2>&1; then pass "B4 container is cleaned up"; else fail "B4 container is cleaned up"; fi

# ─── Artifact equivalence: every successful variant built the same thing ─────

hr
log "Diffing the artifacts of all successful variants..."
REF_EXTRACT="$OUT_DIR/extract-b1"
if [ -f "$OUT_DIR/b1.zip" ]; then
  mkdir -p "$REF_EXTRACT"
  unzip -q "$OUT_DIR/b1.zip" -d "$REF_EXTRACT"
  for variant in b2 b3; do
    case "$variant" in
      b2) zip_path="$OUT_DIR/b2.zip" ;;
      b3) zip_path="$COPY_ROOT/releases/logger_$VERSION.zip" ;;
    esac
    if [ ! -f "$zip_path" ]; then
      fail "artifact diff B1 vs ${variant^^} (missing $zip_path)"
      continue
    fi
    extract="$OUT_DIR/extract-$variant"
    mkdir -p "$extract"
    unzip -q "$zip_path" -d "$extract"
    if diff -r "$REF_EXTRACT" "$extract" > "$OUT_DIR/diff-$variant.txt" 2>&1; then
      pass "artifact of ${variant^^} is identical to B1"
    else
      fail "artifact of ${variant^^} differs from B1"
      head -10 "$OUT_DIR/diff-$variant.txt" >&2
    fi
  done
  # The expanded folder legitimately contains the zip itself (build.sh zips
  # inside the release folder); the zip does not contain itself.
  if diff -r --exclude .logger-build --exclude "logger_$VERSION.zip" "$REF_EXTRACT" "$OUT_DIR/b1-expanded" > "$OUT_DIR/diff-b1-expanded.txt" 2>&1; then
    pass "B1 --output-dir folder matches the B1 zip"
  else
    fail "B1 --output-dir folder matches the B1 zip"
    head -10 "$OUT_DIR/diff-b1-expanded.txt" >&2
  fi
else
  fail "artifact diff skipped (reference zip from B1 missing)"
fi

# ─── Summary ──────────────────────────────────────────────────────────────────

hr
for r in "${RESULTS[@]}"; do printf '%s\n' "$r"; done
hr
printf 'Build-tooling results: %s passed, %s failed\n' "$PASS_COUNT" "$FAIL_COUNT"
hr
[ "$FAIL_COUNT" -eq 0 ]

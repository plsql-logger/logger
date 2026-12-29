#!/usr/bin/env bash
# Start one ready database image from a factory result, then hand its SQL
# connection to the normal container-agnostic Logger test entrypoint.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/lib/admin_env.sh"
. "$SCRIPT_DIR/lib/harness.sh"
. "$SCRIPT_DIR/lib/image_result.sh"

usage() {
  cat <<'EOF'
Usage: tests/run-tests-with-image.sh --result FILE [options]

Required:
  --result FILE          Image-factory result JSON containing a database image

Options:
  --version VERSION      Logger version. Default: repository VERSION
  --prefix PREFIX        Prefix for container and database test objects
  --output-dir DIR       Test output directory
  --port PORT            Local Oracle listener port. Default: 15215
  --scenario NAME        Scenario A, B or all. Default: all
  --full-matrix          Run upgrade A and restricted fresh install B in parallel
  --keep-container       Keep the container, volume, and secret after the run
  --keep-env             Keep temporary Logger database objects
  --help                 Show this help

This wrapper consumes a locally prepared Free + APEX image via result JSON
and Podman. For official Oracle images, use run-tests-fresh.sh instead.
EOF
}

RESULT=""; VERSION="$(<"$SCRIPT_DIR/../VERSION")"; PREFIX=""; OUTPUT_DIR=""; PORT=15215
SCENARIO=all; FULL_MATRIX=0; KEEP_CONTAINER=0; KEEP_ENV=0
option_value() {
  local option="$1" value="${2-}"
  [[ -n "$value" && "$value" != --* ]] || die "$option requires a value"
  printf '%s' "$value"
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --result) RESULT="$(option_value "$1" "${2-}")"; shift 2 ;;
    --version) VERSION="$(option_value "$1" "${2-}")"; shift 2 ;;
    --prefix) PREFIX="$(option_value "$1" "${2-}")"; shift 2 ;;
    --output-dir) OUTPUT_DIR="$(option_value "$1" "${2-}")"; shift 2 ;;
    --port) PORT="$(option_value "$1" "${2-}")"; shift 2 ;;
    --scenario) SCENARIO="$(option_value "$1" "${2-}")"; shift 2 ;;
    --full-matrix) FULL_MATRIX=1; shift ;;
    --keep-container) KEEP_CONTAINER=1; shift ;;
    --keep-env) KEEP_ENV=1; shift ;;
    --help) usage; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done
[[ -n "$RESULT" && -f "$RESULT" ]] || die "--result must name an existing factory result JSON"
[[ "$VERSION" =~ ^[0-9]{2}\.[0-9]+\.[0-9]+$ ]] || die "Invalid --version: $VERSION"
if [[ ! "$PORT" =~ ^[0-9]+$ ]] || (( PORT < 1 || PORT > 65535 )); then
  die "--port must be between 1 and 65535"
fi
for cmd in podman ruby; do command -v "$cmd" >/dev/null 2>&1 || die "Required command not found: $cmd"; done

IMAGE_OUTPUT="$(read_free_image_result "$RESULT")" || die "Invalid image-factory result: $RESULT"
mapfile -t IMAGE_VALUES <<<"$IMAGE_OUTPUT"
IMAGE="${IMAGE_VALUES[0]:-}"; EXPECTED_ID="${IMAGE_VALUES[1]:-}"
ACTUAL_ID="$(podman image inspect --format '{{.Id}}' "$IMAGE" 2>/dev/null)" || die "Database image is not present locally: $IMAGE"
[[ "$ACTUAL_ID" == "$EXPECTED_ID" ]] || die "Database image ID differs from the factory result"

oracle_sql_cmd >/dev/null || exit 2
PREFIX="$(sanitize_prefix "${PREFIX:-LG$(date '+%m%d%H%M%S')}")"
OUTPUT_DIR="${OUTPUT_DIR:-$SCRIPT_DIR/tmp/$PREFIX/image}"
CONTAINER="plsql-logger-image-${PREFIX}"
VOLUME="${CONTAINER}-data"; SECRET="${CONTAINER}-oracle-pwd"
# Fixed on purpose. The container is disposable and listens on 127.0.0.1 only.
PASSWORD="Logger_Image_1"; PASSWORD_FILE="$(mktemp)"; CONTAINER_ID=""; SECRET_ID=""; VOLUME_CREATED=0; CID_FILE="${PASSWORD_FILE}.cid"
RUN_LABEL="dev.rdtbk.logger.run=$(basename "$PASSWORD_FILE")"
printf '%s' "$PASSWORD" > "$PASSWORD_FILE"

cleanup() {
  # Podman keeps the container if it cannot start it, for example on a used port.
  if [[ -z "$CONTAINER_ID" && -s "$CID_FILE" ]]; then CONTAINER_ID=$(<"$CID_FILE"); KEEP_CONTAINER=0; fi
  rm -f "$PASSWORD_FILE" "$CID_FILE"
  if [[ -z "$CONTAINER_ID" || "$KEEP_CONTAINER" -eq 0 ]]; then
    if [[ -n "$CONTAINER_ID" ]]; then podman rm -f "$CONTAINER_ID" >/dev/null || true; fi
    if (( VOLUME_CREATED )) && [[ "$(podman volume inspect -f '{{index .Labels "dev.rdtbk.logger.run"}}' "$VOLUME")" == "${RUN_LABEL#*=}" ]]; then
      podman volume rm "$VOLUME" >/dev/null || true
    fi
    if [[ -n "$SECRET_ID" ]]; then podman secret rm "$SECRET_ID" >/dev/null || true; fi
  else
    printf 'Container kept running: %s (port %s)\n' "$CONTAINER" "$PORT"
  fi
}
trap cleanup EXIT

podman container exists "$CONTAINER" && die "Container already exists: $CONTAINER"
podman volume exists "$VOLUME" && die "Volume already exists: $VOLUME"
podman secret inspect "$SECRET" >/dev/null 2>&1 && die "Secret already exists: $SECRET"
podman volume create --label "$RUN_LABEL" --label dev.rdtbk.project=plsql-logger "$VOLUME" >/dev/null
VOLUME_CREATED=1
new_secret=$(podman secret create --label "$RUN_LABEL" "$SECRET" "$PASSWORD_FILE")
SECRET_ID=$new_secret
new_container=$(podman run -d --cidfile "$CID_FILE" --name "$CONTAINER" --pull never --label dev.rdtbk.project=plsql-logger \
  --secret "${SECRET},target=oracle_pwd" -v "${VOLUME}:/opt/oracle/oradata:Z" \
  -p "127.0.0.1:${PORT}:1521" "$IMAGE")

CONTAINER_ID=$new_container
deadline=$((SECONDS + 900))
until logs="$(podman logs "$CONTAINER" 2>&1 || true)" && grep -q 'DATABASE IS READY TO USE' <<<"$logs"; do
  (( SECONDS < deadline )) || { podman logs "$CONTAINER"; die "Database image did not become ready"; }
  [[ "$(podman inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null || true)" == true ]] || {
    podman logs "$CONTAINER" || true; die "Database image exited before readiness";
  }
  sleep 5
done

ADMIN_CONNECT="sys/$PASSWORD@//127.0.0.1:$PORT/FREEPDB1 as sysdba"
connect_log="$(mktemp)"
check_connect "$ADMIN_CONNECT" "$connect_log" || { cat "$connect_log" >&2; rm -f "$connect_log"; die "Database does not accept SQL connections"; }
rm -f "$connect_log"

args=(--version "$VERSION" --prefix "$PREFIX" --output-dir "$OUTPUT_DIR" --scenario "$SCENARIO")
[[ "$FULL_MATRIX" -eq 0 ]] || args+=(--full-matrix)
[[ "$KEEP_ENV" -eq 0 ]] || args+=(--keep-env)
LOGGER_ADMIN_CONNECT="$ADMIN_CONNECT" "$SCRIPT_DIR/run-tests.sh" "${args[@]}"

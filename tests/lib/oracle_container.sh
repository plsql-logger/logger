#!/usr/bin/env bash
# Disposable Logger databases, using Oracle's images directly with Podman.
# Start parameters follow the Oracle Free and ADB Free image contracts.
# Deliberately limited to the lifecycle needed by Logger's fresh wrappers.

oracle_container() (
  set -euo pipefail
  local provider="${1:?provider required}" action="${2:?action required}"
  shift 2
  local instance="" port=1521 tls_port=1521 mtls_port=1522 https_port=8443 mongo_port=27017
  local password_file="" admin_file="" wallet_file="" started_file="" replace=0 option value
  local image name secret admin_secret wallet_secret
  local timeout="${LOGGER_CONTAINER_WAIT_TIMEOUT:-1800}" deadline logs running
  local label=dev.rdtbk.logger.database
  local -a args

  error() { printf 'Oracle container: %s\n' "$*" >&2; exit 1; }
  log() { printf '[oracle-container/%s] %s\n' "$provider" "$*"; }
  number() {
    [[ "$2" =~ ^[0-9]+$ && ${#2} -le 5 ]] || error "$1 must be between 1 and $3"
    value=$((10#$2))
    (( value >= 1 && value <= $3 )) || error "$1 must be between 1 and $3"
    printf '%s' "$value"
  }
  while (( $# )); do
    option="$1"; shift
    if [[ "$option" == --replace ]]; then replace=1; continue; fi
    (( $# )) && [[ -n "$1" && "$1" != --* ]] || error "$option requires a value"
    value="$1"; shift
    case "$option" in
      --instance) instance="$value" ;;
      --port) port="$(number "$option" "$value" 65535)" || exit 1 ;;
      --sql-tls-port) tls_port="$(number "$option" "$value" 65535)" || exit 1 ;;
      --mtls-port) mtls_port="$(number "$option" "$value" 65535)" || exit 1 ;;
      --https-port) https_port="$(number "$option" "$value" 65535)" || exit 1 ;;
      --mongo-port) mongo_port="$(number "$option" "$value" 65535)" || exit 1 ;;
      --oracle-password-file) password_file="$value" ;;
      --admin-password-file) admin_file="$value" ;;
      --wallet-password-file) wallet_file="$value" ;;
      --started-file) started_file="$value" ;;
      *) error "unknown option: $option" ;;
    esac
  done
  [[ "$instance" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || error "invalid instance name"
  timeout="$(number LOGGER_CONTAINER_WAIT_TIMEOUT "$timeout" 86400)" || exit 1
  case "$provider" in
    free) image="${LOGGER_FREE_IMAGE:-container-registry.oracle.com/database/free:latest}" ;;
    adb-free)
      image="${LOGGER_ADB_FREE_IMAGE:-container-registry.oracle.com/database/adb-free:latest-26ai}"
      [[ "$tls_port" != "$mtls_port" && "$tls_port" != "$https_port" && "$tls_port" != "$mongo_port" &&
         "$mtls_port" != "$https_port" && "$mtls_port" != "$mongo_port" && "$https_port" != "$mongo_port" ]] ||
        error "ADB host ports must be different"
      ;;
    *) error "unknown database provider: $provider" ;;
  esac
  case "$action" in start|wait|rm|metadata) ;; *) error "unknown action: $action" ;; esac
  name="plsql-logger-${provider}-${instance}"
  secret="${name}-oracle-pwd"
  admin_secret="${name}-admin-password"
  wallet_secret="${name}-wallet-password"

  exists() { podman container exists "$name" >/dev/null 2>&1; }
  owned() {
    [[ "$(podman inspect -f "{{index .Config.Labels \"$label\"}}" "$name")" == "$provider" ]] ||
      error "refusing to modify container without Logger ownership label: $name"
  }
  local -a created_secrets=() candidates=("$secret")
  local created_container="" cid_file=""
  if [[ "$provider" == adb-free ]]; then candidates=("$admin_secret" "$wallet_secret"); fi

  remove() {
    local target id container_id="" info
    local -a ids=()
    # Resolve and validate the entire set before deleting anything. Never
    # resolve a name a second time for deletion after checking ownership.
    if exists; then
      info=$(podman inspect -f "{{.Id}} {{index .Config.Labels \"$label\"}}" "$name") || exit 1
      container_id=${info%% *}
      [[ -n "$container_id" && "$info" == "$container_id $provider" ]] ||
        error "refusing to modify unrelated container: $name"
    else
      [[ $? == 1 ]] || error "cannot check container: $name"
    fi
    for target in "${candidates[@]}"; do
      if podman secret exists "$target"; then
        info=$(podman secret inspect -f "{{.ID}} {{.Spec.Name}} {{index .Spec.Labels \"$label\"}}" "$target") || exit 1
        id=${info%% *}
        [[ -n "$id" && "$info" == "$id $target $provider" ]] ||
          error "refusing to remove unrelated or unlabelled secret: $target"
        ids+=("$id")
      else
        [[ $? == 1 ]] || error "cannot check secret: $target"
      fi
    done
    if [[ -n "$container_id" ]]; then podman rm -f --volumes "$container_id" >/dev/null || exit 1; fi
    for id in "${ids[@]}"; do podman secret rm "$id" >/dev/null || exit 1; done
  }
  create_secret() {
    local id
    id=$(podman secret create --label "$label=$provider" "$1" "$2") || exit 1
    [[ -n "$id" ]] || error "missing secret ID"
    created_secrets+=("$id")
  }
  rollback_start() {
    local id
    # Podman keeps the container if it cannot start it, for example on a used port.
    if [[ -n "$cid_file" ]]; then
      if [[ -s "$cid_file" ]]; then created_container=$(<"$cid_file"); fi
      rm -f "$cid_file"
    fi
    if [[ -n "$created_container" ]]; then podman rm -f --volumes "$created_container" >/dev/null || true; fi
    for id in "${created_secrets[@]}"; do podman secret rm "$id" >/dev/null || true; done
  }
  credential() {
    [[ -f "$1" && -s "$1" ]] || error "password file missing or empty: $1"
    value="$(<"$1")"
    [[ -n "$value" && "$value" != *$'\n'* && "$value" != *$'\r'* ]] || error "password must contain one nonempty line"
  }
  metadata() {
    if [[ "$provider" == free ]]; then
      printf 'ORACLE_CONTAINER_NAME=%q\nORACLE_HOST=127.0.0.1\nORACLE_PORT=%q\nORACLE_SERVICE=FREEPDB1\n' "$name" "$port"
    else
      printf 'ADB_CONTAINER_NAME=%q\nADB_HOST=127.0.0.1\nADB_SQL_TLS_PORT=%q\nADB_DATABASE_NAME=MYATP\n' "$name" "$tls_port"
    fi
  }

  case "$action" in
    metadata) metadata ;;
    rm) remove ;;
    start)
      [[ -z "$started_file" || -d "$(dirname "$started_file")" ]] || error "start marker directory does not exist"
      # Validate credentials before replacing any existing database.
      if [[ "$provider" == free ]]; then credential "$password_file";
      else credential "$admin_file"; credential "$wallet_file"; fi
      if exists; then
        owned
        if (( ! replace )); then
          [[ "$(podman inspect -f '{{.State.Running}}' "$name")" == true ]] ||
            error "container is stopped; use --replace (omit --reuse-existing in wrappers)"
          [[ "$(podman inspect -f '{{.Config.Image}}' "$name")" == "$image" ]] || error "existing container uses another image"
          value="$port"; [[ "$provider" == free ]] || value="$tls_port"
          [[ "$(podman inspect -f '{{index .Config.Labels "dev.rdtbk.logger.port"}}' "$name")" == "$value" ]] || error "existing container uses another SQL port"
          log "Container $name is already running"
          if [[ -n "$started_file" ]]; then touch "$started_file" || exit 1; fi
          exit 0
        fi
      fi
      remove || exit 1
      # Roll back partially created secrets/container on a failed start.
      trap rollback_start EXIT
      trap 'exit 130' INT
      trap 'exit 143' TERM
      args=(run -d --name "$name" --pull missing --label "$label=$provider")
      if [[ "$provider" == free ]]; then
        create_secret "$secret" "$password_file"
        args+=(--secret "$secret,target=oracle_pwd" -p "127.0.0.1:$port:1521"
          --label "dev.rdtbk.logger.port=$port" -e ORACLE_CHARACTERSET=AL32UTF8
          -e ENABLE_ARCHIVELOG=false -e ENABLE_FORCE_LOGGING=false)
      else
        create_secret "$admin_secret" "$admin_file"
        create_secret "$wallet_secret" "$wallet_file"
        args+=(--cap-add SYS_ADMIN --device /dev/fuse
          --secret "$admin_secret,type=env,target=ADMIN_PASSWORD"
          --secret "$wallet_secret,type=env,target=WALLET_PASSWORD"
          --label "dev.rdtbk.logger.port=$tls_port"
          -p "127.0.0.1:$tls_port:1522" -p "127.0.0.1:$mtls_port:1522"
          -p "127.0.0.1:$https_port:8443" -p "127.0.0.1:$mongo_port:27017"
          -e WORKLOAD_TYPE=ATP -e DATABASE_NAME=MYATP)
      fi
      log "Starting $name from $image"
      local run_id
      cid_file=$(mktemp -u)
      run_id=$(podman "${args[@]}" --cidfile "$cid_file" "$image") || exit 1
      created_container=$run_id
      if [[ -n "$started_file" ]]; then touch "$started_file" || exit 1; fi
      rm -f "$cid_file"
      trap - EXIT
      ;;
    wait)
      if [[ "$provider" == adb-free ]]; then
        for value in curl openssl timeout; do
          command -v "$value" >/dev/null || error "required command not found: $value"
        done
      fi
      exists || error "container does not exist: $name"
      owned
      deadline=$((SECONDS + timeout))
      while (( SECONDS < deadline )); do
        running="$(podman inspect -f '{{.State.Running}}' "$name")"
        [[ "$running" == true ]] || { podman logs "$name" >&2; error "container exited before readiness"; }
        logs="$(podman logs "$name" 2>&1)"
        if [[ "$provider" == free ]]; then
          if [[ "$logs" == *'DATABASE IS READY TO USE'* ]] && podman exec "$name" bash -lc '
            oracle_pwd="$(cat /run/secrets/oracle_pwd)"
            printf "set define off\nwhenever oserror exit failure rollback\nwhenever sqlerror exit failure rollback\nconnect system/\"%s\"@FREEPDB1\nselect 1 from dual;\nexit success\n" "$oracle_pwd" | sqlplus -L -S /nolog
          ' >/dev/null 2>&1; then log "Database is ready"; exit 0; fi
        else
          if curl --max-time 5 --insecure --fail --silent "https://127.0.0.1:$https_port/ords/" >/dev/null &&
            timeout 5 openssl s_client -connect "127.0.0.1:$tls_port" </dev/null >/dev/null 2>&1; then
            log "HTTPS and SQL/TLS endpoints are ready"; exit 0
          fi
        fi
        sleep 5
      done
      podman logs "$name" >&2
      error "database did not become ready within $timeout seconds"
      ;;
  esac
)

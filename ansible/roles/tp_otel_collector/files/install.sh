#!/usr/bin/env bash
# Managed by tp_otel_collector. Make changes in the repository, not on the server.
# https://github.com/testpress/tp_otel_collector
# Standalone Docker installer/updater for the shared OpenTelemetry Collector bundle.

set -euo pipefail

DEFAULT_REPO="https://github.com/testpress/tp_otel_collector.git"
DEFAULT_INSTALL_DIR="/etc/otel-collector"
DEFAULT_CONTAINER_NAME="tp-otel-collector"
DEFAULT_NETWORK="host"
DEFAULT_CPUS="1.0"
DEFAULT_MEMORY="2048m"
DEFAULT_LOG_MAX_SIZE="20m"
DEFAULT_LOG_MAX_FILE="3"

usage() {
  cat <<'EOF'
Usage:
  install.sh --env-file PATH [options]
  install.sh --release REF --env-file PATH [options]
  curl .../install.sh | bash -s -- --release REF --env-file PATH [options]

Install or update the shared OpenTelemetry Collector container on a Docker host.
Validates the exact selected configuration and settings file with the pinned
Collector image before modifying installed files or replacing the running container.
If replacement startup fails, restores the previous config files and container.

Source options:
  (default)                Use bundle files from this release checkout (resolved
                           relative to install.sh, not the caller's working dir)
  --release REF            Pinned tag or commit to fetch (required via stdin)
  --repo URL               Git repository URL for --release
                           (default: https://github.com/testpress/tp_otel_collector.git)

Required settings:
  --env-file PATH          Host-owned env file passed to docker --env-file

Integration and runtime options:
  --enable-gunicorn        Enable integrations/gunicorn.yaml (omit to disable)
  --install-dir PATH       Host install directory (default: /etc/otel-collector)
  --container-name NAME    Docker container name (default: tp-otel-collector)
  --network MODE           Docker network mode (default: host)
  --cpus LIMIT             Container CPU limit (default: 1.0)
  --memory LIMIT           Container memory limit (default: 2048m)
  --log-max-size SIZE      Docker json-file max-size (default: 20m)
  --log-max-file COUNT     Docker json-file max-file (default: 3)
  -h, --help               Show this help message
EOF
}

log() {
  printf '[collector-bootstrap] %s\n' "$*"
}

die() {
  printf '[collector-bootstrap] ERROR: %s\n' "$*" >&2
  exit 1
}

abs_existing_dir() {
  local dir="$1"
  [[ -d "$dir" ]] || die "Directory not found: $dir"
  (cd "$dir" && pwd -P)
}

abs_existing_file() {
  local file="$1"
  [[ -f "$file" && -r "$file" ]] || die "Readable file not found: $file"
  local dir
  dir="$(abs_existing_dir "$(dirname "$file")")"
  printf '%s/%s\n' "$dir" "$(basename "$file")"
}

abs_target_dir() {
  local path="$1"
  if [[ "$path" != /* ]]; then
    path="$(pwd -P)/$path"
  fi
  local -a parts=()
  local segment
  local IFS='/'
  for segment in $path; do
    case "$segment" in
      ""|".") continue ;;
      "..")
        if [[ ${#parts[@]} -gt 0 ]]; then
          unset 'parts[-1]'
        fi
        ;;
      *) parts+=("$segment") ;;
    esac
  done
  if [[ ${#parts[@]} -eq 0 ]]; then
    printf '/\n'
  else
    printf '/%s\n' "${parts[*]}"
  fi
}

extract_image() {
  local manifest="$1"
  sed -n '/^[[:space:]]*#/d; s/^[[:space:]]*image:[[:space:]]*//p' "$manifest" \
    | head -n 1 \
    | sed -E "s/[[:space:]]+#.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//; s/^[\"']//; s/[\"']$//"
}

sort_words() {
  if [[ $# -eq 0 ]]; then
    return 0
  fi
  printf '%s\n' "$@" | LC_ALL=C sort | paste -sd ' ' -
}

release_ref=""
repo_url="$DEFAULT_REPO"
env_file=""
gunicorn_enabled="false"
install_dir="$DEFAULT_INSTALL_DIR"
container_name="$DEFAULT_CONTAINER_NAME"
network_mode="$DEFAULT_NETWORK"
cpus="$DEFAULT_CPUS"
memory="$DEFAULT_MEMORY"
log_max_size="$DEFAULT_LOG_MAX_SIZE"
log_max_file="$DEFAULT_LOG_MAX_FILE"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release)
      [[ $# -ge 2 ]] || die "--release requires a value"
      release_ref="$2"
      shift 2
      ;;
    --repo)
      [[ $# -ge 2 ]] || die "--repo requires a value"
      repo_url="$2"
      shift 2
      ;;
    --env-file)
      [[ $# -ge 2 ]] || die "--env-file requires a value"
      env_file="$2"
      shift 2
      ;;
    --enable-gunicorn)
      gunicorn_enabled="true"
      shift
      ;;
    --install-dir)
      [[ $# -ge 2 ]] || die "--install-dir requires a value"
      install_dir="$2"
      shift 2
      ;;
    --container-name)
      [[ $# -ge 2 ]] || die "--container-name requires a value"
      container_name="$2"
      shift 2
      ;;
    --network)
      [[ $# -ge 2 ]] || die "--network requires a value"
      network_mode="$2"
      shift 2
      ;;
    --cpus)
      [[ $# -ge 2 ]] || die "--cpus requires a value"
      cpus="$2"
      shift 2
      ;;
    --memory)
      [[ $# -ge 2 ]] || die "--memory requires a value"
      memory="$2"
      shift 2
      ;;
    --log-max-size)
      [[ $# -ge 2 ]] || die "--log-max-size requires a value"
      log_max_size="$2"
      shift 2
      ;;
    --log-max-file)
      [[ $# -ge 2 ]] || die "--log-max-file requires a value"
      log_max_file="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1 (see --help)"
      ;;
  esac
done

if [[ -n "$release_ref" && "$release_ref" == -* ]]; then
  die "--release requires a non-option value"
fi
if [[ -z "$env_file" ]]; then
  die "Must specify --env-file PATH (see --help)"
fi

env_file="$(abs_existing_file "$env_file")"
install_dir="$(abs_target_dir "$install_dir")"

command -v docker >/dev/null 2>&1 || die "docker CLI is required"
docker info >/dev/null 2>&1 || die "Docker daemon is not reachable"

tmp_dir="$(mktemp -d)"
backup_dir="$tmp_dir/backup"
cid_file="$tmp_dir/new.cid"
needs_rollback="false"
had_install_dir="false"
had_integrations_dir="false"
backup_container="${container_name}.rollback-$$"
backup_container_active="false"
old_container_id=""
new_container_id=""
old_was_running="false"

restore_managed_file() {
  local rel="$1"
  local src="$backup_dir/$rel"
  local dst="$install_dir/$rel"
  if [[ -f "$src" ]]; then
    install -d -m 0755 "$(dirname "$dst")"
    install -m 0644 "$src" "$dst"
  else
    rm -f "$dst"
  fi
}

rollback() {
  set +e
  local rollback_ok="true"
  log "Replacement failed; rolling back '$container_name' and '$install_dir'..." >&2

  # Remove only a newly created replacement container; never remove $old_container_id.
  if [[ -n "$new_container_id" && "$new_container_id" != "$old_container_id" ]]; then
    if ! docker rm -f "$new_container_id" >/dev/null; then
      log "ERROR: Failed to remove failed replacement container '$new_container_id'." >&2
      rollback_ok="false"
    fi
  fi

  restore_managed_file "release.yaml"
  restore_managed_file "base.yaml"
  restore_managed_file "integrations/gunicorn.yaml"
  if [[ "$had_integrations_dir" != "true" ]]; then
    rmdir "$install_dir/integrations" 2>/dev/null || true
  fi
  if [[ "$had_install_dir" != "true" ]]; then
    rmdir "$install_dir" 2>/dev/null || true
  fi

  if [[ -n "$old_container_id" ]]; then
    if [[ "$backup_container_active" == "true" ]]; then
      if ! docker rename "$old_container_id" "$container_name" >/dev/null; then
        log "ERROR: Failed to rename backup container '$backup_container' ($old_container_id) back to '$container_name'." >&2
        rollback_ok="false"
      fi
    fi

    if [[ "$old_was_running" == "true" ]]; then
      local current_running
      current_running="$(docker inspect -f '{{.State.Running}}' "$old_container_id" 2>/dev/null || printf 'false')"
      if [[ "$current_running" != "true" ]]; then
        if ! docker start "$old_container_id" >/dev/null; then
          log "ERROR: Failed to restart original container '$container_name' ($old_container_id) during rollback." >&2
          rollback_ok="false"
        fi
      fi
    fi

    if [[ "$rollback_ok" == "true" ]]; then
      log "Rolled back to previous container '$container_name' ($old_container_id, was_running=$old_was_running)." >&2
    else
      log "ERROR: Rollback of '$container_name' ($old_container_id) was incomplete; manual inspection required." >&2
    fi
  fi
}

on_exit() {
  local rc=$?
  if [[ "$needs_rollback" == "true" ]]; then
    rollback
  fi
  rm -rf "$tmp_dir"
  exit "$rc"
}
trap on_exit EXIT

src_bundle=""
if [[ -n "$release_ref" ]]; then
  command -v git >/dev/null 2>&1 || die "git CLI is required when using --release"
  git_tmp="$tmp_dir/repo"
  log "Fetching collector bundle at ref '$release_ref' from '$repo_url'..."
  git init -q "$git_tmp"
  git -C "$git_tmp" remote add origin "$repo_url"
  GIT_TERMINAL_PROMPT=0 git -C "$git_tmp" fetch -q --depth 1 origin "$release_ref" \
    || die "Failed to fetch ref '$release_ref' from '$repo_url'. Check network access or use a release checkout."
  GIT_TERMINAL_PROMPT=0 git -C "$git_tmp" checkout -q FETCH_HEAD
  if [[ -f "$git_tmp/base.yaml" && -f "$git_tmp/release.yaml" ]]; then
    src_bundle="$git_tmp"
  elif [[ -f "$git_tmp/collector/base.yaml" && -f "$git_tmp/collector/release.yaml" ]]; then
    src_bundle="$git_tmp/collector"
  else
    die "Ref '$release_ref' does not contain base.yaml and release.yaml"
  fi
else
  # Stdin execution has no stable script path; require --release so the bundle is fetched explicitly.
  script_path="${BASH_SOURCE[0]:-}"
  if [[ -z "$script_path" || "$script_path" == "-" || "$script_path" == "bash" || ! -e "$script_path" ]]; then
    die "install.sh via stdin requires --release REF --env-file PATH. See --help."
  fi
  script_dir="$(cd -- "$(dirname -- "$script_path")" && pwd -P)"
  if [[ -f "$script_dir/base.yaml" && -f "$script_dir/release.yaml" ]]; then
    src_bundle="$script_dir"
  elif [[ -f "$script_dir/collector/base.yaml" && -f "$script_dir/collector/release.yaml" ]]; then
    src_bundle="$script_dir/collector"
  else
    die "Could not locate base.yaml and release.yaml next to install.sh ($script_dir). Run from a release checkout or pass --release REF."
  fi
fi

[[ -s "$src_bundle/base.yaml" ]] || die "Missing or empty $src_bundle/base.yaml"
[[ -s "$src_bundle/release.yaml" ]] || die "Missing or empty $src_bundle/release.yaml"
if [[ "$gunicorn_enabled" == "true" ]]; then
  [[ -s "$src_bundle/integrations/gunicorn.yaml" ]] || die "Missing or empty $src_bundle/integrations/gunicorn.yaml"
fi

image="$(extract_image "$src_bundle/release.yaml")"
if [[ -z "$image" || "$image" =~ [[:space:]] ]]; then
  die "Could not parse a valid Collector image from $src_bundle/release.yaml"
fi

stage_dir="$tmp_dir/stage"
mkdir -p "$stage_dir"
cp "$src_bundle/release.yaml" "$stage_dir/release.yaml"
cp "$src_bundle/base.yaml" "$stage_dir/base.yaml"

validate_mounts=(-v "$stage_dir/base.yaml:/etc/otel-collector/base.yaml:ro")
run_mounts=(-v "$install_dir/base.yaml:/etc/otel-collector/base.yaml:ro")
collector_args=(--config=/etc/otel-collector/base.yaml)
expected_mount_list=("$install_dir/base.yaml->/etc/otel-collector/base.yaml")

if [[ "$gunicorn_enabled" == "true" ]]; then
  mkdir -p "$stage_dir/integrations"
  cp "$src_bundle/integrations/gunicorn.yaml" "$stage_dir/integrations/gunicorn.yaml"
  validate_mounts+=(-v "$stage_dir/integrations/gunicorn.yaml:/etc/otel-collector/integrations/gunicorn.yaml:ro")
  run_mounts+=(-v "$install_dir/integrations/gunicorn.yaml:/etc/otel-collector/integrations/gunicorn.yaml:ro")
  collector_args+=(--config=/etc/otel-collector/integrations/gunicorn.yaml)
  expected_mount_list+=("$install_dir/integrations/gunicorn.yaml->/etc/otel-collector/integrations/gunicorn.yaml")
fi

log "Validating candidate config with image '$image' (gunicorn=$gunicorn_enabled)..."
docker run --rm \
  --env-file "$env_file" \
  "${validate_mounts[@]}" \
  "$image" \
  validate "${collector_args[@]}"

config_sha="$(
  {
    printf 'gunicorn=%s\n' "$gunicorn_enabled"
    printf 'release.yaml %s\n' "$(sha256sum "$stage_dir/release.yaml" | awk '{print $1}')"
    printf 'base.yaml %s\n' "$(sha256sum "$stage_dir/base.yaml" | awk '{print $1}')"
    if [[ "$gunicorn_enabled" == "true" ]]; then
      printf 'integrations/gunicorn.yaml %s\n' "$(sha256sum "$stage_dir/integrations/gunicorn.yaml" | awk '{print $1}')"
    fi
  } | sha256sum | awk '{print $1}'
)"
env_sha="$(sha256sum "$env_file" | awk '{print $1}')"
runtime_sha="$(
  printf 'network=%s\ncpus=%s\nmemory=%s\nlog_max_size=%s\nlog_max_file=%s\n' \
    "$network_mode" "$cpus" "$memory" "$log_max_size" "$log_max_file" \
    | sha256sum | awk '{print $1}'
)"

files_match="true"
if [[ ! -f "$install_dir/release.yaml" ]] || ! cmp -s "$stage_dir/release.yaml" "$install_dir/release.yaml"; then
  files_match="false"
fi
if [[ ! -f "$install_dir/base.yaml" ]] || ! cmp -s "$stage_dir/base.yaml" "$install_dir/base.yaml"; then
  files_match="false"
fi
if [[ "$gunicorn_enabled" == "true" ]]; then
  if [[ ! -f "$install_dir/integrations/gunicorn.yaml" ]] || ! cmp -s "$stage_dir/integrations/gunicorn.yaml" "$install_dir/integrations/gunicorn.yaml"; then
    files_match="false"
  fi
else
  if [[ -e "$install_dir/integrations/gunicorn.yaml" ]]; then
    files_match="false"
  fi
fi

expected_cmd="${collector_args[*]}"
expected_mounts="$(sort_words "${expected_mount_list[@]}")"
container_matches="false"
if docker container inspect "$container_name" >/dev/null 2>&1; then
  c_running="$(docker inspect -f '{{.State.Running}}' "$container_name")"
  c_image="$(docker inspect -f '{{.Config.Image}}' "$container_name")"
  c_network="$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$container_name")"
  c_cmd="$(docker inspect -f '{{range $i, $a := .Config.Cmd}}{{if $i}} {{end}}{{$a}}{{end}}' "$container_name")"
  c_mounts_raw="$(docker inspect -f '{{range .Mounts}}{{.Source}}->{{.Destination}}{{"\n"}}{{end}}' "$container_name")"
  c_mounts="$(printf '%s\n' "$c_mounts_raw" | sed '/^$/d' | LC_ALL=C sort | paste -sd ' ' - || true)"
  c_cfg_sha="$(docker inspect -f '{{index .Config.Labels "io.testpress.otel-collector.config-sha256"}}' "$container_name")"
  c_env_sha="$(docker inspect -f '{{index .Config.Labels "io.testpress.otel-collector.env-sha256"}}' "$container_name")"
  c_runtime_sha="$(docker inspect -f '{{index .Config.Labels "io.testpress.otel-collector.runtime-sha256"}}' "$container_name")"
  c_gunicorn="$(docker inspect -f '{{index .Config.Labels "io.testpress.otel-collector.gunicorn-enabled"}}' "$container_name")"

  if [[ "$c_running" == "true" \
     && "$c_image" == "$image" \
     && "$c_network" == "$network_mode" \
     && "$c_cmd" == "$expected_cmd" \
     && "$c_mounts" == "$expected_mounts" \
     && "$c_cfg_sha" == "$config_sha" \
     && "$c_env_sha" == "$env_sha" \
     && "$c_runtime_sha" == "$runtime_sha" \
     && "$c_gunicorn" == "$gunicorn_enabled" ]]; then
    container_matches="true"
  fi
fi

if [[ "$files_match" == "true" && "$container_matches" == "true" ]]; then
  log "Collector '$container_name' is already up to date; no changes required."
  exit 0
fi

# Snapshot existing managed files before mutating $install_dir so rollback can restore them cleanly.
[[ -d "$install_dir" ]] && had_install_dir="true"
[[ -d "$install_dir/integrations" ]] && had_integrations_dir="true"
mkdir -p "$backup_dir/integrations"
for rel in release.yaml base.yaml integrations/gunicorn.yaml; do
  if [[ -f "$install_dir/$rel" ]]; then
    cp -p "$install_dir/$rel" "$backup_dir/$rel"
  fi
done

if docker container inspect "$container_name" >/dev/null 2>&1; then
  old_container_id="$(docker inspect -f '{{.Id}}' "$container_name")"
  old_was_running="$(docker inspect -f '{{.State.Running}}' "$old_container_id")"
fi

needs_rollback="true"

if [[ -n "$old_container_id" ]]; then
  if [[ "$old_was_running" == "true" ]]; then
    log "Stopping existing container '$container_name' ($old_container_id) cleanly..."
    docker stop "$old_container_id" >/dev/null
  fi
  docker rename "$old_container_id" "$backup_container" >/dev/null
  backup_container_active="true"
fi

log "Installing Collector bundle into '$install_dir'..."
install -d -m 0755 "$install_dir"
install -m 0644 "$stage_dir/release.yaml" "$install_dir/release.yaml"
install -m 0644 "$stage_dir/base.yaml" "$install_dir/base.yaml"
if [[ "$gunicorn_enabled" == "true" ]]; then
  install -d -m 0755 "$install_dir/integrations"
  install -m 0644 "$stage_dir/integrations/gunicorn.yaml" "$install_dir/integrations/gunicorn.yaml"
else
  rm -f "$install_dir/integrations/gunicorn.yaml"
  rmdir "$install_dir/integrations" 2>/dev/null || true
fi

log "Starting replacement container '$container_name' ($image)..."
run_rc=0
docker run -d \
  --cidfile "$cid_file" \
  --name "$container_name" \
  --restart unless-stopped \
  --network "$network_mode" \
  --cpus "$cpus" \
  --memory "$memory" \
  --env-file "$env_file" \
  --log-driver json-file \
  --log-opt "max-size=$log_max_size" \
  --log-opt "max-file=$log_max_file" \
  --label "io.testpress.otel-collector.config-sha256=$config_sha" \
  --label "io.testpress.otel-collector.env-sha256=$env_sha" \
  --label "io.testpress.otel-collector.runtime-sha256=$runtime_sha" \
  --label "io.testpress.otel-collector.gunicorn-enabled=$gunicorn_enabled" \
  "${run_mounts[@]}" \
  "$image" \
  "${collector_args[@]}" >/dev/null || run_rc=$?

if [[ -s "$cid_file" ]]; then
  new_container_id="$(tr -d '[:space:]' < "$cid_file")"
elif current_id="$(docker inspect -f '{{.Id}}' "$container_name" 2>/dev/null || true)" \
  && [[ -n "$current_id" && "$current_id" != "$old_container_id" ]]; then
  new_container_id="$current_id"
fi

if [[ "$run_rc" -ne 0 ]]; then
  die "Failed to create or start replacement container '$container_name'"
fi

sleep 2
c_running="$(docker inspect -f '{{.State.Running}}' "$new_container_id")"
c_restarting="$(docker inspect -f '{{.State.Restarting}}' "$new_container_id")"
c_restarts="$(docker inspect -f '{{.RestartCount}}' "$new_container_id")"
if [[ "$c_running" != "true" || "$c_restarting" == "true" || "$c_restarts" -gt 0 ]]; then
  docker logs --tail 50 "$new_container_id" >&2 || true
  die "Replacement container '$container_name' failed to stay running (running=$c_running, restarting=$c_restarting, restarts=$c_restarts)"
fi

needs_rollback="false"
if [[ -n "$old_container_id" ]]; then
  log "Removing superseded backup container '$backup_container' ($old_container_id)..."
  docker rm -f "$old_container_id" >/dev/null
  backup_container_active="false"
fi

log "Collector '$container_name' is running (gunicorn=$gunicorn_enabled)."

#!/usr/bin/env bash
# Shared state directory, permission, ownership, and cache GC helpers for OmaStash.

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/omastash"
IMAGE_DIR="$STATE_DIR/images"
TRANSFORM_DIR="$STATE_DIR/transforms"
STAGING_DIR="$STATE_DIR/staging"
STATE_FILE="$STATE_DIR/state.json"

MAX_CACHE_BYTES="${OMASTASH_MAX_CACHE_BYTES:-104857600}"  # 100 MiB
MAX_CACHE_FILES="${OMASTASH_MAX_CACHE_FILES:-200}"

umask 077

require_private_dir() {
  local dir="$1"
  local uid
  uid="$(id -u)"

  if [[ -L "$dir" ]]; then
    echo "refusing symlink state directory: $dir" >&2
    return 1
  fi
  if [[ -e "$dir" && ! -d "$dir" ]]; then
    echo "expected directory at state path: $dir" >&2
    return 1
  fi
  if [[ ! -d "$dir" ]]; then
    mkdir -p -m 0700 "$dir"
  fi
  local owner
  owner="$(stat -c '%u' "$dir")"
  if [[ "$owner" != "$uid" ]]; then
    echo "state directory not owned by current user ($uid): $dir (owner=$owner)" >&2
    return 1
  fi
  chmod 0700 "$dir"
}

require_private_file() {
  local path="$1"
  local uid
  uid="$(id -u)"

  [[ -e "$path" ]] || return 0
  if [[ -L "$path" ]]; then
    echo "refusing symlink file: $path" >&2
    return 1
  fi
  if [[ ! -f "$path" ]]; then
    echo "expected regular file: $path" >&2
    return 1
  fi
  local owner
  owner="$(stat -c '%u' "$path")"
  if [[ "$owner" != "$uid" ]]; then
    echo "file not owned by current user ($uid): $path (owner=$owner)" >&2
    return 1
  fi
  chmod 0600 "$path"
}

ensure_private_state_tree() {
  local base_state="${XDG_STATE_HOME:-$HOME/.local/state}"
  if [[ ! -d "$base_state" ]]; then
    mkdir -p -m 0700 "$base_state"
  fi
  require_private_dir "$STATE_DIR"
  require_private_dir "$IMAGE_DIR"
  require_private_dir "$TRANSFORM_DIR"
  require_private_dir "$STAGING_DIR"
  require_private_file "$STATE_FILE"

  # Migrate permissions on any pre-existing owned cache/staging files.
  local uid
  uid="$(id -u)"
  local dir f owner
  for dir in "$IMAGE_DIR" "$TRANSFORM_DIR" "$STAGING_DIR"; do
    while IFS= read -r -d '' f; do
      if [[ -L "$f" ]]; then
        rm -f -- "$f"
        continue
      fi
      if [[ -f "$f" ]]; then
        owner="$(stat -c '%u' "$f")"
        if [[ "$owner" == "$uid" ]]; then
          chmod 0600 "$f"
        fi
      fi
    done < <(find "$dir" -maxdepth 1 -mindepth 1 -print0 2>/dev/null)
  done
}

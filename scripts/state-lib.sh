#!/usr/bin/env bash
# Shared state directory, permission, ownership, locking, and cache budget helpers for OmaStash.

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/omastash"
IMAGE_DIR="$STATE_DIR/images"
TRANSFORM_DIR="$STATE_DIR/transforms"
STAGING_DIR="$STATE_DIR/staging"
STATE_FILE="$STATE_DIR/state.json"

MAX_CACHE_BYTES="${OMASTASH_MAX_CACHE_BYTES:-104857600}"  # 100 MiB
MAX_CACHE_FILES="${OMASTASH_MAX_CACHE_FILES:-200}"
STAGING_TTL_SECS="${OMASTASH_STAGING_TTL:-60}"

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

with_state_lock() {
  require_private_dir "$STATE_DIR"
  local lock_file="$STATE_DIR/.state.lock"
  if [[ -L "$lock_file" ]]; then
    echo "refusing symlink lock file: $lock_file" >&2
    return 1
  fi
  local rc=0
  (
    flock -x 9
    "$@"
  ) 9>"$lock_file" || rc=$?
  chmod 0600 "$lock_file" 2>/dev/null || true
  return "$rc"
}

# Enforce aggregate byte and file-count budgets across images/, transforms/, and staging/
# BEFORE staging a new artifact. Must be called under with_state_lock.
reserve_cache_budget_unlocked() {
  local incoming_bytes="$1"
  local target_path="$2"
  ensure_private_state_tree
  python3 - "$STATE_FILE" "$IMAGE_DIR" "$TRANSFORM_DIR" "$STAGING_DIR" "$MAX_CACHE_BYTES" "$MAX_CACHE_FILES" "$incoming_bytes" "$target_path" <<'PY'
import json
import os
import sys

state_file, image_dir, transform_dir, staging_dir, max_bytes_s, max_files_s, inc_bytes_s, target_path = sys.argv[1:9]
max_bytes = max(0, int(max_bytes_s))
max_files = max(0, int(max_files_s))
inc_bytes = max(0, int(inc_bytes_s))
target_abs = os.path.abspath(target_path)
uid = os.getuid()

if max_files < 1 or inc_bytes > max_bytes:
    sys.exit(3)

referenced = set()
pinned_paths = set()
items = []
state_obj = None

if os.path.exists(state_file):
    if os.path.islink(state_file) or not os.path.isfile(state_file):
        sys.exit(1)
    with open(state_file, "r", encoding="utf-8") as f:
        state_obj = json.load(f)
    raw_items = state_obj if isinstance(state_obj, list) else state_obj.get("items", [])
    if isinstance(raw_items, list):
        items = raw_items
        for it in items:
            if isinstance(it, dict) and it.get("path"):
                p = os.path.abspath(str(it["path"]))
                referenced.add(p)
                if it.get("pinned") or it.get("stashed"):
                    pinned_paths.add(p)

entries = []
existing_target_size = 0
target_already_exists = False

for bucket, d in (("staging", staging_dir), ("cache", image_dir), ("cache", transform_dir)):
    if not os.path.isdir(d) or os.path.islink(d):
        continue
    for name in os.listdir(d):
        full = os.path.abspath(os.path.join(d, name))
        if os.path.islink(full):
            try:
                os.unlink(full)
            except OSError:
                pass
            continue
        if not os.path.isfile(full):
            continue
        try:
            st = os.stat(full)
        except OSError:
            continue
        if st.st_uid != uid:
            continue
        if full == target_abs:
            target_already_exists = True
            existing_target_size = st.st_size
            continue
        # Priority: 0=unreferenced, 1=unpinned referenced, 2=pinned/stashed
        if full not in referenced:
            prio = 0
        elif full in pinned_paths:
            prio = 2
        else:
            prio = 1
        entries.append((prio, st.st_mtime, full, st.st_size))

delta_bytes = max(0, inc_bytes - existing_target_size) if target_already_exists else inc_bytes
delta_files = 0 if target_already_exists else 1

total_bytes = sum(x[3] for x in entries) + existing_target_size + delta_bytes
total_files = len(entries) + (1 if target_already_exists else 0) + delta_files

removed = []
if total_bytes > max_bytes or total_files > max_files:
    entries.sort(key=lambda x: (x[0], x[1]))
    for prio, mtime, full, size in entries:
        if total_bytes <= max_bytes and total_files <= max_files:
            break
        try:
            os.unlink(full)
            removed.append(full)
            total_bytes -= size
            total_files -= 1
        except OSError:
            pass

if total_bytes > max_bytes or total_files > max_files:
    sys.exit(3)

if removed and isinstance(state_obj, dict) and isinstance(items, list):
    removed_set = set(removed)
    new_items = [it for it in items if not (isinstance(it, dict) and it.get("path") and os.path.abspath(str(it["path"])) in removed_set)]
    if len(new_items) != len(items):
        state_obj["items"] = new_items
        tmp = state_file + f".budget.{os.getpid()}"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(state_obj, f, indent=2)
            f.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, state_file)
PY
}

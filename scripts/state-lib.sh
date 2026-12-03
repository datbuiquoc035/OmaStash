#!/usr/bin/env bash
# Shared state directory, permission, ownership, locking, migration, and cache budget helpers for OmaStash.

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

_harden_existing_tree() {
  local root_dir="$1"
  local uid
  uid="$(id -u)"

  [[ -e "$root_dir" ]] || return 0
  require_private_dir "$root_dir"

  local sub f owner
  for sub in "$root_dir/images" "$root_dir/transforms" "$root_dir/staging"; do
    [[ -e "$sub" ]] || continue
    require_private_dir "$sub"
  done
  for f in "$root_dir/state.json" "$root_dir/.state.lock"; do
    [[ -e "$f" ]] || continue
    require_private_file "$f"
  done

  for sub in "$root_dir/images" "$root_dir/transforms" "$root_dir/staging"; do
    [[ -d "$sub" && ! -L "$sub" ]] || continue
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
    done < <(find "$sub" -maxdepth 1 -mindepth 1 -print0 2>/dev/null)
  done
}

protect_and_migrate_legacy_state_unlocked() {
  [[ -n "${HOME:-}" ]] || return 0
  local legacy_dir="$HOME/.local/state/omastash"
  [[ -e "$legacy_dir" ]] || return 0

  local same_dir
  same_dir=$(python3 -c 'import os, sys; print("1" if os.path.abspath(sys.argv[1]) == os.path.abspath(sys.argv[2]) else "0")' "$legacy_dir" "$STATE_DIR")
  [[ "$same_dir" == "0" ]] || return 0

  # Validate and anchor destination directories BEFORE touching or migrating legacy data.
  ensure_private_state_tree
  # Always harden permissions on legacy clipboard data before switching paths.
  _harden_existing_tree "$legacy_dir"

  local legacy_state="$legacy_dir/state.json"
  if [[ ! -f "$legacy_state" || -L "$legacy_state" || -e "$STATE_FILE" ]]; then
    return 0
  fi

  python3 - "$legacy_dir" "$STATE_DIR" "$STATE_FILE" <<'PY'
import errno
import json
import os
import shutil
import stat
import sys

legacy_dir, new_dir, new_state_file = [os.path.abspath(p) for p in sys.argv[1:4]]
legacy_state_file = os.path.join(legacy_dir, "state.json")
uid = os.getuid()
SUBDIRS = ("images", "transforms", "staging")

def open_owned_dir(path, create=False):
    if create and not os.path.exists(path):
        os.makedirs(path, mode=0o700, exist_ok=True)
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        st = os.fstat(fd)
        if st.st_uid != uid:
            raise PermissionError(f"directory not owned by uid {uid}: {path}")
        os.fchmod(fd, 0o700)
        return fd
    except Exception:
        os.close(fd)
        raise

def has_file(dir_fd, name):
    try:
        st = os.stat(name, dir_fd=dir_fd, follow_symlinks=False)
        return stat.S_ISREG(st.st_mode) and st.st_uid == uid
    except FileNotFoundError:
        return False

def copy_anchored_keep_source(src_dir_fd, dst_dir_fd, name):
    try:
        st_dst = os.stat(name, dir_fd=dst_dir_fd, follow_symlinks=False)
        if stat.S_ISLNK(st_dst.st_mode):
            os.unlink(name, dir_fd=dst_dir_fd)
    except FileNotFoundError:
        pass

    try:
        in_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=src_dir_fd)
    except FileNotFoundError:
        if has_file(dst_dir_fd, name):
            dst_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dst_dir_fd)
            try:
                os.fchmod(dst_fd, 0o600)
            finally:
                os.close(dst_fd)
            return "already_at_dst"
        return None

    try:
        st_src = os.fstat(in_fd)
        if not stat.S_ISREG(st_src.st_mode) or st_src.st_uid != uid:
            return None
        os.fchmod(in_fd, 0o600)
        if not has_file(dst_dir_fd, name):
            tmp_name = f".{name}.mig.{os.getpid()}"
            out_fd = os.open(tmp_name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=dst_dir_fd)
            try:
                with os.fdopen(out_fd, "wb") as out_f:
                    while True:
                        chunk = os.read(in_fd, 65536)
                        if not chunk:
                            break
                        out_f.write(chunk)
                    out_f.flush()
                    os.fchmod(out_f.fileno(), 0o600)
                os.replace(tmp_name, name, src_dir_fd=dst_dir_fd, dst_dir_fd=dst_dir_fd)
            except Exception:
                try:
                    os.unlink(tmp_name, dir_fd=dst_dir_fd)
                except OSError:
                    pass
                raise
        dst_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dst_dir_fd)
        try:
            os.fchmod(dst_fd, 0o600)
        finally:
            os.close(dst_fd)
        return "copied"
    finally:
        os.close(in_fd)

legacy_root_fd = open_owned_dir(legacy_dir, create=False)
new_root_fd = open_owned_dir(new_dir, create=True)
src_sub_fds = {}
dst_sub_fds = {}

try:
    for sub in SUBDIRS:
        src_sub = os.path.join(legacy_dir, sub)
        if os.path.exists(src_sub):
            src_sub_fds[sub] = open_owned_dir(src_sub, create=False)
        dst_sub_fds[sub] = open_owned_dir(os.path.join(new_dir, sub), create=True)

    state_in_fd = os.open("state.json", os.O_RDONLY | os.O_NOFOLLOW, dir_fd=legacy_root_fd)
    try:
        st_state = os.fstat(state_in_fd)
        if not stat.S_ISREG(st_state.st_mode) or st_state.st_uid != uid:
            raise PermissionError("legacy state.json is not a user-owned regular file")
        with os.fdopen(state_in_fd, "r", encoding="utf-8") as f:
            state_obj = json.load(f)
    except Exception:
        raise

    to_unlink = []
    raw_items = state_obj if isinstance(state_obj, list) else (state_obj.get("items", []) if isinstance(state_obj, dict) else [])
    if isinstance(raw_items, list):
        for it in raw_items:
            if not isinstance(it, dict) or not it.get("path"):
                continue
            p = os.path.abspath(str(it["path"]))
            for sub in SUBDIRS:
                old_prefix = os.path.join(legacy_dir, sub) + os.sep
                if p.startswith(old_prefix):
                    rel = p[len(old_prefix):]
                    # Only accept single-segment filenames directly inside the anchored subdir.
                    if not rel or "/" in rel or rel in (".", ".."):
                        break
                    src_fd = src_sub_fds.get(sub)
                    dst_fd = dst_sub_fds[sub]
                    dst = os.path.join(new_dir, sub, rel)
                    if src_fd is None:
                        if has_file(dst_fd, rel):
                            it["path"] = dst
                        break
                    status = copy_anchored_keep_source(src_fd, dst_fd, rel)
                    if status is not None:
                        it["path"] = dst
                        if status == "copied":
                            to_unlink.append((src_fd, rel))
                    break

    tmp_state_name = f".state.json.mig.{os.getpid()}"
    out_state_fd = os.open(tmp_state_name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=new_root_fd)
    try:
        with os.fdopen(out_state_fd, "w", encoding="utf-8") as f:
            json.dump(state_obj, f, indent=2)
            f.write("\n")
            f.flush()
            os.fchmod(f.fileno(), 0o600)
        os.replace(tmp_state_name, "state.json", src_dir_fd=new_root_fd, dst_dir_fd=new_root_fd)
    except Exception:
        try:
            os.unlink(tmp_state_name, dir_fd=new_root_fd)
        except OSError:
            pass
        raise

    # Only remove legacy files after the new state.json has been atomically committed.
    for src_fd, rel in to_unlink:
        try:
            os.unlink(rel, dir_fd=src_fd)
        except OSError:
            pass
    try:
        os.unlink("state.json", dir_fd=legacy_root_fd)
    except OSError:
        pass
finally:
    for fd in list(src_sub_fds.values()) + list(dst_sub_fds.values()):
        os.close(fd)
    os.close(legacy_root_fd)
    os.close(new_root_fd)
PY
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
  _harden_existing_tree "$STATE_DIR"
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
# BEFORE staging a new artifact, preserving pinned and stashed entries.
# Must be called under with_state_lock.
reserve_cache_budget_unlocked() {
  local incoming_bytes="$1"
  local target_path="$2"
  protect_and_migrate_legacy_state_unlocked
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

evictable = []
protected_bytes = 0
protected_files = 0
existing_target_size = 0
target_already_exists = False

for d in (staging_dir, image_dir, transform_dir):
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
        if full in pinned_paths:
            protected_bytes += st.st_size
            protected_files += 1
        else:
            # 0=unreferenced, 1=unpinned/unstashed history
            prio = 0 if full not in referenced else 1
            evictable.append((prio, st.st_mtime, full, st.st_size))

delta_bytes = max(0, inc_bytes - existing_target_size) if target_already_exists else inc_bytes
delta_files = 0 if target_already_exists else 1

total_bytes = protected_bytes + sum(x[3] for x in evictable) + existing_target_size + delta_bytes
total_files = protected_files + len(evictable) + (1 if target_already_exists else 0) + delta_files

removed = []
if total_bytes > max_bytes or total_files > max_files:
    evictable.sort(key=lambda x: (x[0], x[1]))
    for prio, mtime, full, size in evictable:
        if total_bytes <= max_bytes and total_files <= max_files:
            break
        try:
            os.unlink(full)
            removed.append(full)
            total_bytes -= size
            total_files -= 1
        except OSError:
            pass

# Never evict pinned or stashed entries for an automatic capture.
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

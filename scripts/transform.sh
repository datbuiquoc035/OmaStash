#!/usr/bin/env bash
set -euo pipefail
umask 077

export PATH="/usr/bin:/usr/local/bin:/usr/share/omarchy/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=state-lib.sh
source "$SCRIPT_DIR/state-lib.sh"

ensure_private_state_tree

has_cmd() {
  command -v "$1" >/dev/null 2>&1 && echo "true" || echo "false"
}

require_file() {
  local path="${1:-}"
  [[ -n "$path" && -f "$path" && -r "$path" ]] || {
    echo "missing or unreadable file: ${path:-<none>}" >&2
    exit 1
  }
}

cmd_caps() {
  printf '{"tesseract":%s,"magick":%s,"qrencode":%s,"zbarimg":%s,"wl_copy":%s}\n' \
    "$(has_cmd tesseract)" \
    "$(has_cmd magick)" \
    "$(has_cmd qrencode)" \
    "$(has_cmd zbarimg)" \
    "$(has_cmd wl-copy)"
}

cmd_ocr() {
  local path="${1:-}"
  require_file "$path"
  command -v tesseract >/dev/null 2>&1 || { echo "tesseract not installed" >&2; exit 1; }
  timeout 30s tesseract "$path" stdout --psm 6 2>/dev/null
}

_stage_transform_unlocked() {
  local tmp_src="$1"
  local dest="$2"
  local size="$3"
  require_private_dir "$STAGING_DIR"
  if [[ -L "$dest" ]]; then
    rm -f -- "$dest"
  fi
  reserve_cache_budget_unlocked "$size" "$dest" || return 1
  chmod 0600 "$tmp_src"
  mv -f -- "$tmp_src" "$dest"
}

cmd_optimize() {
  local path="${1:-}"
  require_file "$path"
  command -v magick >/dev/null 2>&1 || { echo "imagemagick (magick) not installed" >&2; exit 1; }
  require_private_dir "$STAGING_DIR"

  local before_bytes stem hash out tmp_out after_bytes
  before_bytes=$(stat -c '%s' "$path")
  stem=$(basename "$path")
  stem="${stem%.*}"
  stem=$(printf '%s' "$stem" | tr -cd 'A-Za-z0-9._-')
  [[ -n "$stem" ]] || stem="image"
  hash=$(sha256sum "$path" | awk '{print substr($1, 1, 12)}')
  out="$STAGING_DIR/opt-${stem}-clean-${hash}.webp"
  tmp_out=$(mktemp --tmpdir="$STAGING_DIR" opt.XXXXXX.webp)
  chmod 0600 "$tmp_out"

  if ! timeout 30s magick "$path" -auto-orient -strip -quality 88 "$tmp_out"; then
    rm -f -- "$tmp_out"
    exit 1
  fi
  after_bytes=$(stat -c '%s' "$tmp_out")
  if ! with_state_lock _stage_transform_unlocked "$tmp_out" "$out" "$after_bytes"; then
    rm -f -- "$tmp_out"
    echo "cache budget exceeded" >&2
    exit 1
  fi

  jq -cn --arg path "$out" --arg mime "image/webp" \
    --argjson beforeBytes "$before_bytes" --argjson afterBytes "$after_bytes" \
    '{path:$path, mime:$mime, beforeBytes:$beforeBytes, afterBytes:$afterBytes}'
}

read_payload() {
  if [[ "${1:-}" == "--b64" ]]; then
    local line=""
    IFS= read -r line || true
    printf '%s' "$line" | base64 -d
  else
    cat
  fi
}

cmd_qr_encode() {
  command -v qrencode >/dev/null 2>&1 || { echo "qrencode not installed" >&2; exit 1; }
  require_private_dir "$STAGING_DIR"
  local payload hash out tmp_out size
  payload=$(read_payload "${1:-}" | head -c 4096)
  [[ -n "$payload" ]] || { echo "empty QR payload" >&2; exit 1; }
  hash=$(printf '%s' "$payload" | sha256sum | awk '{print substr($1, 1, 12)}')
  out="$STAGING_DIR/qr-${hash}.png"
  tmp_out=$(mktemp --tmpdir="$STAGING_DIR" qr.XXXXXX.png)
  chmod 0600 "$tmp_out"

  if ! printf '%s' "$payload" | timeout 15s qrencode -s 8 -m 2 -o "$tmp_out"; then
    rm -f -- "$tmp_out"
    exit 1
  fi
  size=$(stat -c '%s' "$tmp_out")
  if ! with_state_lock _stage_transform_unlocked "$tmp_out" "$out" "$size"; then
    rm -f -- "$tmp_out"
    echo "cache budget exceeded" >&2
    exit 1
  fi

  jq -cn --arg path "$out" --arg mime "image/png" --argjson size "$size" \
    '{path:$path, mime:$mime, size:$size}'
}

cmd_qr_decode() {
  local path="${1:-}"
  require_file "$path"
  command -v zbarimg >/dev/null 2>&1 || { echo "zbarimg not installed" >&2; exit 1; }
  timeout 15s zbarimg --quiet --raw "$path"
}

cmd_copy_text() {
  command -v wl-copy >/dev/null 2>&1 || { echo "wl-copy not installed" >&2; exit 1; }
  read_payload "${1:-}" | wl-copy
}

cmd_copy_file() {
  local mime="${1:-application/octet-stream}"
  local path="${2:-}"
  require_file "$path"
  command -v wl-copy >/dev/null 2>&1 || { echo "wl-copy not installed" >&2; exit 1; }
  wl-copy --type "$mime" <"$path"
}

cmd_copy_uris() {
  command -v wl-copy >/dev/null 2>&1 || { echo "wl-copy not installed" >&2; exit 1; }
  read_payload "${1:-}" | wl-copy --type text/uri-list
}

cmd_stat_files() {
  read_payload "${1:-}" | python3 -c '
import json, mimetypes, os, subprocess, sys
paths = [line.rstrip("\n") for line in sys.stdin if line.strip()]
out = []
for p in paths:
    exists = os.path.exists(p)
    is_dir = os.path.isdir(p) if exists else False
    size = os.path.getsize(p) if (exists and os.path.isfile(p)) else 0
    mime = "inode/directory" if is_dir else (mimetypes.guess_type(p)[0] or "")
    if exists and not is_dir and not mime:
        try:
            mime = subprocess.check_output(["file", "--brief", "--mime-type", p], text=True, timeout=2).strip()
        except Exception:
            mime = "application/octet-stream"
    out.append({"path": p, "exists": exists, "isDir": is_dir, "size": size, "mime": mime or "application/octet-stream"})
print(json.dumps(out))
'
}

_write_state_unlocked() {
  ensure_private_state_tree
  protect_and_migrate_legacy_state_unlocked
  require_private_dir "$STATE_DIR"
  require_private_file "$STATE_FILE"
  local tmp_state
  tmp_state=$(mktemp --tmpdir="$STATE_DIR" state.XXXXXX.json)
  chmod 0600 "$tmp_state"
  if ! cat >"$tmp_state"; then
    rm -f -- "$tmp_state"
    return 1
  fi
  chmod 0600 "$tmp_state"
  mv -f -- "$tmp_state" "$STATE_FILE"
}

_gc_unlocked() {
  local strict="${1:-0}"
  local emit_state="${2:-0}"
  ensure_private_state_tree
  protect_and_migrate_legacy_state_unlocked
  python3 - "$STATE_FILE" "$IMAGE_DIR" "$TRANSFORM_DIR" "$STAGING_DIR" "$MAX_CACHE_BYTES" "$MAX_CACHE_FILES" "$STAGING_TTL_SECS" "$strict" "$emit_state" <<'PY'
import json
import os
import stat
import sys
import time

state_file, image_dir, transform_dir, staging_dir, max_bytes_s, max_files_s, staging_ttl_s, strict_s, emit_state_s = sys.argv[1:10]
max_bytes = max(0, int(max_bytes_s))
max_files = max(0, int(max_files_s))
staging_ttl = max(0.0, float(staging_ttl_s))
strict = strict_s == "1"
emit_state = emit_state_s == "1"
now = time.time()
uid = os.getuid()
staging_abs = os.path.abspath(staging_dir)
image_abs = os.path.abspath(image_dir)
transform_abs = os.path.abspath(transform_dir)

def open_owned_dir(path):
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

def staging_dest_info(staged_path):
    name = os.path.basename(staged_path)
    if name.startswith("img-"):
        return ("images", name[4:], os.path.abspath(os.path.join(image_abs, name[4:])))
    if name.startswith("opt-"):
        return ("transforms", name[4:], os.path.abspath(os.path.join(transform_abs, name[4:])))
    return ("transforms", name, os.path.abspath(os.path.join(transform_abs, name)))

dir_fds = {
    "images": open_owned_dir(image_abs),
    "transforms": open_owned_dir(transform_abs),
    "staging": open_owned_dir(staging_abs),
}

try:
    referenced = set()
    pinned_paths = set()
    promoted = {}
    items = []
    state_obj = None
    state_dirty = False

    # Pass 1: Read state.json and collect ALL references first without mutating files.
    # Fail closed if state.json exists and cannot be read/parsed so we never sweep live files.
    if os.path.exists(state_file):
        if os.path.islink(state_file) or not os.path.isfile(state_file):
            sys.stderr.write(f"refusing invalid state file: {state_file}\n")
            sys.exit(1)
        try:
            state_fd = os.open(state_file, os.O_RDONLY | os.O_NOFOLLOW)
            try:
                st_state = os.fstat(state_fd)
                if not stat.S_ISREG(st_state.st_mode) or st_state.st_uid != uid:
                    raise PermissionError("invalid state.json owner or type")
                with os.fdopen(state_fd, "r", encoding="utf-8") as f:
                    state_obj = json.load(f)
            except Exception:
                raise
        except Exception as exc:
            sys.stderr.write(f"failed to parse state.json, aborting gc: {exc}\n")
            sys.exit(1)

        raw_items = state_obj if isinstance(state_obj, list) else (state_obj.get("items", []) if isinstance(state_obj, dict) else [])
        if isinstance(raw_items, list):
            items = raw_items
            for it in items:
                if not isinstance(it, dict) or not it.get("path"):
                    continue
                p = os.path.abspath(str(it["path"]))
                referenced.add(p)
                is_pinned = bool(it.get("pinned") or it.get("stashed"))
                if is_pinned:
                    pinned_paths.add(p)
                if os.path.dirname(p) == staging_abs:
                    _, _, dest = staging_dest_info(p)
                    referenced.add(dest)
                    if is_pinned:
                        pinned_paths.add(dest)

    # Pass 2: Promote referenced staged artifacts per-item using anchored directory fds.
    for it in items:
        if not isinstance(it, dict) or not it.get("path"):
            continue
        p = os.path.abspath(str(it["path"]))
        if os.path.dirname(p) != staging_abs:
            continue
        src_name = os.path.basename(p)
        dst_bucket, dst_name, dest = staging_dest_info(p)
        dst_fd = dir_fds[dst_bucket]
        src_fd = dir_fds["staging"]
        try:
            st_src = os.stat(src_name, dir_fd=src_fd, follow_symlinks=False)
            if stat.S_ISREG(st_src.st_mode) and st_src.st_uid == uid:
                f_in = os.open(src_name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=src_fd)
                try:
                    os.fchmod(f_in, 0o600)
                finally:
                    os.close(f_in)
                os.replace(src_name, dst_name, src_dir_fd=src_fd, dst_dir_fd=dst_fd)
                promoted[p] = dest
                it["path"] = dest
                state_dirty = True
        except FileNotFoundError:
            try:
                st_dst = os.stat(dst_name, dir_fd=dst_fd, follow_symlinks=False)
                if stat.S_ISREG(st_dst.st_mode) and st_dst.st_uid == uid:
                    promoted[p] = dest
                    it["path"] = dest
                    state_dirty = True
            except OSError:
                pass
        except OSError:
            pass

    # Scan anchored directories.
    dir_roots = {
        "images": image_abs,
        "transforms": transform_abs,
        "staging": staging_abs,
    }
    cache_entries = []
    staging_entries = []

    for bucket, d_fd in dir_fds.items():
        root_p = dir_roots[bucket]
        for name in os.listdir(d_fd):
            full = os.path.abspath(os.path.join(root_p, name))
            try:
                st = os.stat(name, dir_fd=d_fd, follow_symlinks=False)
            except OSError:
                continue
            if stat.S_ISLNK(st.st_mode):
                try:
                    os.unlink(name, dir_fd=d_fd)
                except OSError:
                    pass
                continue
            if not stat.S_ISREG(st.st_mode) or st.st_uid != uid:
                continue
            try:
                f_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=d_fd)
                try:
                    os.fchmod(f_fd, 0o600)
                finally:
                    os.close(f_fd)
            except OSError:
                pass
            entry = (bucket, d_fd, name, full, st.st_size, st.st_mtime)
            if bucket == "staging":
                staging_entries.append(entry)
            else:
                cache_entries.append(entry)

    removed = []
    kept = []

    # 1a. Remove unreferenced cache files (spare <5s in non-strict startup mode).
    for entry in cache_entries:
        bucket, d_fd, name, full, size, mtime = entry
        if full not in referenced and (strict or (now - mtime) >= 5.0):
            try:
                os.unlink(name, dir_fd=d_fd)
                removed.append(full)
            except OSError:
                kept.append(entry)
        else:
            kept.append(entry)

    # 1b. Expire stale unreferenced staging files, and track remaining staging files in aggregate limits.
    for entry in staging_entries:
        bucket, d_fd, name, full, size, mtime = entry
        if full not in referenced and (now - mtime) >= staging_ttl:
            try:
                os.unlink(name, dir_fd=d_fd)
                removed.append(full)
            except OSError:
                kept.append(entry)
        else:
            kept.append(entry)

    # 2. Enforce aggregate byte and file-count budgets across images/ + transforms/ + staging/,
    #    never evicting pinned or stashed entries.
    total_bytes = sum(x[4] for x in kept)
    total_files = len(kept)

    if total_bytes > max_bytes or total_files > max_files:
        protected = [e for e in kept if e[3] in pinned_paths]
        evictable = [e for e in kept if e[3] not in pinned_paths]

        def evict_key(entry):
            bucket, _, _, full, _, mtime = entry
            if bucket == "staging" and full not in referenced:
                prio = 0 if (now - mtime) >= 5.0 else 2
            else:
                prio = 1
            return (prio, mtime)

        evictable.sort(key=evict_key)
        remaining_evictable = []
        for entry in evictable:
            bucket, d_fd, name, full, size, mtime = entry
            if total_bytes > max_bytes or total_files > max_files:
                try:
                    os.unlink(name, dir_fd=d_fd)
                    removed.append(full)
                    total_bytes -= size
                    total_files -= 1
                    continue
                except OSError:
                    pass
            remaining_evictable.append(entry)
        kept = protected + remaining_evictable

    # 3. Persist promoted or pruned cache paths back into state.json under the lock.
    if isinstance(state_obj, dict) and isinstance(items, list):
        if removed:
            removed_set = set(removed)
            new_items = [it for it in items if not (isinstance(it, dict) and it.get("path") and os.path.abspath(str(it["path"])) in removed_set)]
            if len(new_items) != len(items):
                state_obj["items"] = new_items
                state_dirty = True
        if state_dirty:
            tmp = state_file + f".gc.{os.getpid()}"
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(state_obj, f, indent=2)
                f.write("\n")
                f.flush()
                os.fchmod(f.fileno(), 0o600)
            os.replace(tmp, state_file)

    out = {
        "promoted": promoted,
        "removed": removed,
        "totalBytes": total_bytes,
        "totalFiles": total_files
    }
    if emit_state:
        out["state"] = state_obj if state_obj is not None else {"version": 1, "shelfEdge": "right", "items": []}
    print(json.dumps(out))
finally:
    for fd in dir_fds.values():
        os.close(fd)
PY
}

cmd_save_state() {
  read_payload "${1:-}" | with_state_lock _write_state_unlocked
}

_save_and_gc_unlocked() {
  _write_state_unlocked && _gc_unlocked 1 0
}

cmd_save_and_gc() {
  read_payload "${1:-}" | with_state_lock _save_and_gc_unlocked
}

cmd_gc() {
  with_state_lock _gc_unlocked 0 0
}

cmd_load_and_gc() {
  with_state_lock _gc_unlocked 0 1
}

case "${1:-}" in
  caps) cmd_caps ;;
  ocr) cmd_ocr "${2:-}" ;;
  optimize) cmd_optimize "${2:-}" ;;
  qr-encode) cmd_qr_encode "${2:-}" ;;
  qr-decode) cmd_qr_decode "${2:-}" ;;
  copy-text) cmd_copy_text "${2:-}" ;;
  copy-file) cmd_copy_file "${2:-}" "${3:-}" ;;
  copy-uris) cmd_copy_uris "${2:-}" ;;
  stat-files) cmd_stat_files "${2:-}" ;;
  save-state) cmd_save_state "${2:-}" ;;
  save-and-gc) cmd_save_and_gc "${2:-}" ;;
  gc) cmd_gc ;;
  load-and-gc) cmd_load_and_gc ;;
  *)
    echo "usage: $0 {caps|ocr|optimize|qr-encode|qr-decode|copy-text|copy-file|copy-uris|stat-files|save-state|save-and-gc|gc|load-and-gc}" >&2
    exit 2
    ;;
esac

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
  chmod 0600 "$tmp_out"
  mv -f -- "$tmp_out" "$out"
  after_bytes=$(stat -c '%s' "$out")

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
  chmod 0600 "$tmp_out"
  mv -f -- "$tmp_out" "$out"
  size=$(stat -c '%s' "$out")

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

with_state_lock() {
  require_private_dir "$STATE_DIR"
  local lock_file="$STATE_DIR/.state.lock"
  local rc=0
  (
    flock -x 9
    "$@"
  ) 9>"$lock_file" || rc=$?
  chmod 0600 "$lock_file" 2>/dev/null || true
  return "$rc"
}

_write_state_unlocked() {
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
  ensure_private_state_tree
  python3 - "$STATE_FILE" "$IMAGE_DIR" "$TRANSFORM_DIR" "$STAGING_DIR" "$MAX_CACHE_BYTES" "$MAX_CACHE_FILES" "$strict" <<'PY'
import json
import os
import sys
import time

state_file, image_dir, transform_dir, staging_dir, max_bytes_s, max_files_s, strict_s = sys.argv[1:8]
max_bytes = max(0, int(max_bytes_s))
max_files = max(0, int(max_files_s))
strict = strict_s == "1"
now = time.time()
uid = os.getuid()
staging_abs = os.path.abspath(staging_dir)

def staging_dest(staged_path):
    name = os.path.basename(staged_path)
    if name.startswith("img-"):
        return os.path.abspath(os.path.join(image_dir, name[4:]))
    if name.startswith("opt-"):
        return os.path.abspath(os.path.join(transform_dir, name[4:]))
    return os.path.abspath(os.path.join(transform_dir, name))

referenced = set()
pinned_paths = set()
promoted = {}
items = []
state_obj = None
state_dirty = False

if os.path.isfile(state_file) and not os.path.islink(state_file):
    try:
        with open(state_file, "r", encoding="utf-8") as f:
            state_obj = json.load(f)
        raw_items = state_obj if isinstance(state_obj, list) else state_obj.get("items", [])
        if isinstance(raw_items, list):
            items = raw_items
            for it in items:
                if not isinstance(it, dict) or not it.get("path"):
                    continue
                p = os.path.abspath(str(it["path"]))
                if os.path.dirname(p) == staging_abs:
                    dest = staging_dest(p)
                    if os.path.isfile(p) and not os.path.islink(p) and os.stat(p).st_uid == uid:
                        os.chmod(p, 0o600)
                        os.replace(p, dest)
                        promoted[p] = dest
                        it["path"] = dest
                        p = dest
                        state_dirty = True
                    elif os.path.isfile(dest) and not os.path.islink(dest) and os.stat(dest).st_uid == uid:
                        promoted[p] = dest
                        it["path"] = dest
                        p = dest
                        state_dirty = True
                referenced.add(p)
                if it.get("pinned") or it.get("stashed"):
                    pinned_paths.add(p)
    except Exception:
        pass

# Expire abandoned staging files older than 1 hour so crashes never leak disk space,
# while never touching active/recent staged artifacts awaiting save-and-gc.
if os.path.isdir(staging_abs) and not os.path.islink(staging_abs):
    for name in os.listdir(staging_abs):
        full = os.path.abspath(os.path.join(staging_abs, name))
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
        if st.st_uid == uid and (now - st.st_mtime) >= 3600.0:
            try:
                os.unlink(full)
            except OSError:
                pass

cache_entries = []
for d in (image_dir, transform_dir):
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
        os.chmod(full, 0o600)
        cache_entries.append((full, st.st_size, st.st_mtime))

removed = []
kept = []

# 1. Remove any cache file not referenced by state.json.
#    In non-strict (startup) mode, spare files newer than 5s as extra defense-in-depth.
for full, size, mtime in cache_entries:
    if full not in referenced and (strict or (now - mtime) >= 5.0):
        try:
            os.unlink(full)
            removed.append(full)
        except OSError:
            kept.append((full, size, mtime))
    else:
        kept.append((full, size, mtime))

# 2. Enforce aggregate byte and file-count budgets, evicting oldest unpinned first,
#    then oldest overall if still over budget.
total_bytes = sum(x[1] for x in kept)
total_files = len(kept)

if total_bytes > max_bytes or total_files > max_files:
    kept.sort(key=lambda x: (1 if x[0] in pinned_paths else 0, x[2]))
    remaining = []
    for full, size, mtime in kept:
        if total_bytes > max_bytes or total_files > max_files:
            try:
                os.unlink(full)
                removed.append(full)
                total_bytes -= size
                total_files -= 1
                continue
            except OSError:
                pass
        remaining.append((full, size, mtime))
    kept = remaining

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
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(state_obj, f, indent=2)
            f.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, state_file)

print(json.dumps({
    "promoted": promoted,
    "removed": removed,
    "totalBytes": total_bytes,
    "totalFiles": total_files
}))
PY
}

cmd_save_state() {
  read_payload "${1:-}" | with_state_lock _write_state_unlocked
}

_save_and_gc_unlocked() {
  _write_state_unlocked && _gc_unlocked 1
}

cmd_save_and_gc() {
  read_payload "${1:-}" | with_state_lock _save_and_gc_unlocked
}

cmd_gc() {
  with_state_lock _gc_unlocked 0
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
  *)
    echo "usage: $0 {caps|ocr|optimize|qr-encode|qr-decode|copy-text|copy-file|copy-uris|stat-files|save-state|save-and-gc|gc}" >&2
    exit 2
    ;;
esac

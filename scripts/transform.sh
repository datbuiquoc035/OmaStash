#!/usr/bin/env bash
set -euo pipefail

export PATH="/usr/bin:/usr/local/bin:/usr/share/omarchy/bin:$PATH"

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/omastash"
TRANSFORM_DIR="$STATE_DIR/transforms"
mkdir -p "$TRANSFORM_DIR"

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

  local before_bytes stem hash out after_bytes
  before_bytes=$(stat -c '%s' "$path")
  stem=$(basename "$path")
  stem="${stem%.*}"
  stem=$(printf '%s' "$stem" | tr -cd 'A-Za-z0-9._-')
  [[ -n "$stem" ]] || stem="image"
  hash=$(sha256sum "$path" | awk '{print substr($1, 1, 12)}')
  out="$TRANSFORM_DIR/${stem}-clean-${hash}.webp"

  timeout 30s magick "$path" -auto-orient -strip -quality 88 "$out"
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
  local payload hash out size
  payload=$(read_payload "${1:-}" | head -c 4096)
  [[ -n "$payload" ]] || { echo "empty QR payload" >&2; exit 1; }
  hash=$(printf '%s' "$payload" | sha256sum | awk '{print substr($1, 1, 12)}')
  out="$TRANSFORM_DIR/qr-${hash}.png"
  printf '%s' "$payload" | timeout 15s qrencode -s 8 -m 2 -o "$out"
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
  *)
    echo "usage: $0 {caps|ocr|optimize|qr-encode|qr-decode|copy-text|copy-file|copy-uris|stat-files}" >&2
    exit 2
    ;;
esac

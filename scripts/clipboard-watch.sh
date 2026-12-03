#!/usr/bin/env bash
set -euo pipefail
umask 077

export PATH="/usr/bin:/usr/local/bin:/usr/share/omarchy/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=state-lib.sh
source "$SCRIPT_DIR/state-lib.sh"

ensure_private_state_tree

MAX_BYTES=$((20 * 1024 * 1024))
tmp_file=""

cleanup() {
  if [[ -n "${tmp_file:-}" && -e "$tmp_file" ]]; then
    rm -f -- "$tmp_file"
  fi
}
trap cleanup EXIT

is_sensitive() {
  if [[ "${CLIPBOARD_STATE:-}" == "sensitive" ]]; then
    return 0
  fi
  local types
  types=$(timeout 2s wl-paste --list-types 2>/dev/null || true)
  if grep -qx 'x-kde-passwordManagerHint' <<<"$types"; then
    return 0
  fi
  return 1
}

read_bounded() {
  require_private_dir "$STATE_DIR"
  tmp_file=$(mktemp --tmpdir="$STATE_DIR" clip.XXXXXX)
  chmod 0600 "$tmp_file"
  timeout 2s "$@" | head -c "$MAX_BYTES" >"$tmp_file" || true
  [[ -s "$tmp_file" ]]
}

_stage_image_unlocked() {
  local tmp_src="$1"
  local dest="$2"
  local size="$3"
  require_private_dir "$STAGING_DIR"
  if [[ -L "$dest" ]]; then
    rm -f -- "$dest"
  fi
  if ! reserve_cache_budget_unlocked "$size" "$dest"; then
    return 1
  fi
  if [[ -e "$dest" ]]; then
    require_private_file "$dest"
    rm -f -- "$tmp_src"
  else
    mv -f -- "$tmp_src" "$dest"
    chmod 0600 "$dest"
  fi
}

emit_image() {
  local mime="$1"
  shift
  is_sensitive && exit 0
  read_bounded "$@" || exit 0

  local ext="${mime#image/}"
  ext="${ext%%;*}"
  [[ "$ext" == "jpeg" ]] && ext="jpg"
  [[ "$ext" == "svg+xml" ]] && ext="svg"
  [[ -z "$ext" ]] && ext="png"

  local hash size dest
  hash=$(sha256sum "$tmp_file" | awk '{print $1}')
  size=$(stat -c '%s' "$tmp_file")
  # Stage outside live IMAGE_DIR under lock after enforcing aggregate cache budget.
  dest="$STAGING_DIR/img-$hash.$ext"
  if ! with_state_lock _stage_image_unlocked "$tmp_file" "$dest" "$size"; then
    rm -f -- "$tmp_file"
    tmp_file=""
    exit 0
  fi
  tmp_file=""

  jq -cn --arg mime "$mime" --arg path "$dest" --argjson size "$size" \
    '{type:"image", mime:$mime, path:$path, size:$size}'
}

emit_text() {
  is_sensitive && exit 0
  read_bounded "$@" || exit 0

  python3 -c '
import json, sys
raw = sys.stdin.buffer.read()
if not raw.strip():
    sys.exit(0)
text = raw.decode("utf-8", errors="replace")
print(json.dumps({"type": "text", "text": text}, ensure_ascii=False))
' <"$tmp_file"
}

emit_uris() {
  is_sensitive && exit 0
  read_bounded "$@" || exit 0

  python3 -c '
import json, os, sys, urllib.parse
raw = sys.stdin.buffer.read().decode("utf-8", errors="replace")
paths = []
for line in raw.splitlines():
    s = line.strip()
    if not s or s.startswith("#"):
        continue
    if s.startswith("file://"):
        parsed = urllib.parse.urlparse(s)
        path = urllib.parse.unquote(parsed.path)
        if path and os.path.exists(path):
            paths.append(path)
if paths:
    print(json.dumps({"type": "files", "paths": paths}, ensure_ascii=False))
' <"$tmp_file"
}

snapshot() {
  is_sensitive && exit 0
  local types
  types=$(timeout 2s wl-paste --list-types 2>/dev/null || true)
  [[ -n "$types" ]] || exit 0

  if grep -qx 'text/uri-list' <<<"$types"; then
    emit_uris wl-paste --type text/uri-list
    exit 0
  fi

  local mime
  for mime in image/png image/jpeg image/webp image/gif image/bmp image/tiff; do
    if grep -qx "$mime" <<<"$types"; then
      emit_image "$mime" wl-paste --type "$mime"
      exit 0
    fi
  done

  if grep -q '^text/' <<<"$types" || grep -qx 'UTF8_STRING' <<<"$types" || grep -qx 'STRING' <<<"$types"; then
    emit_text wl-paste --type text --no-newline
  fi
}

watch_loop() {
  local self
  self="$(readlink -f "$0")"
  local pids=()

  trap 'for p in "${pids[@]:-}"; do kill "$p" 2>/dev/null || true; done; wait 2>/dev/null || true' EXIT INT TERM

  setpriv --pdeathsig TERM wl-paste --type text --watch "$self" emit-text &
  pids+=("$!")
  setpriv --pdeathsig TERM wl-paste --type image/png --watch "$self" emit-image image/png &
  pids+=("$!")
  setpriv --pdeathsig TERM wl-paste --type text/uri-list --watch "$self" emit-uris &
  pids+=("$!")

  wait
}

case "${1:-snapshot}" in
  snapshot) snapshot ;;
  emit-text) emit_text cat ;;
  emit-image) emit_image "${2:-image/png}" cat ;;
  emit-uris) emit_uris cat ;;
  watch) watch_loop ;;
  *)
    echo "usage: $0 {snapshot|emit-text|emit-image <mime>|emit-uris|watch}" >&2
    exit 2
    ;;
esac

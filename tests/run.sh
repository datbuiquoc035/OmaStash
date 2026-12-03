#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/omastash-test.XXXXXX")"
trap 'rm -rf -- "$TMP_DIR"' EXIT

export HOME="$TMP_DIR/home"
export XDG_STATE_HOME="$TMP_DIR/state"
mkdir -p "$HOME/.local/state" "$XDG_STATE_HOME"

pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

echo "==> 1. Omarchy plugin validation & repository hygiene"
omarchy plugin validate "$ROOT_DIR" || fail "omarchy plugin validate failed"
pass "omarchy plugin validate"

symlinks=$(find "$ROOT_DIR" -name .git -prune -o -type l -print)
[[ -z "$symlinks" ]] || fail "unexpected symlinks: $symlinks"
pass "no symlinks outside .git"

for sh_file in "$ROOT_DIR"/scripts/*.sh "$ROOT_DIR"/tests/run.sh; do
  [[ -x "$sh_file" ]] || fail "script not executable: $sh_file"
  bash -n "$sh_file" || fail "bash syntax error in $sh_file"
done
pass "shell script permissions and bash -n syntax"

echo "==> 2. Pure JS unit tests (Sanitize, Transforms, Store)"
node - "$ROOT_DIR" <<'EOF'
const assert = require("assert");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const rootDir = process.argv[2];

function loadQmlModule(relPath, cache = {}) {
  const fullPath = path.resolve(rootDir, relPath);
  if (cache[fullPath]) return cache[fullPath];

  let src = fs.readFileSync(fullPath, "utf8");
  const imports = {};
  src = src.replace(/^\.pragma\s+library\s*\n/, "");
  src = src.replace(/^\.import\s+"([^"]+)"\s+as\s+(\w+)\s*\n/gm, (_, dep, alias) => {
    const depRel = path.relative(rootDir, path.resolve(path.dirname(fullPath), dep));
    imports[alias] = loadQmlModule(depRel, cache);
    return "";
  });

  // Expose top-level function declarations on exports object.
  const fnNames = [...src.matchAll(/^function\s+(\w+)\s*\(/gm)].map((m) => m[1]);
  const wrapped = `${src}\n;({ ${fnNames.join(", ")} })`;
  const context = vm.createContext({ ...imports, Date, Math, JSON, Number, String, Array, Object, RegExp, encodeURIComponent, decodeURIComponent, isFinite, isNaN });
  const exportsObj = vm.runInContext(wrapped, context, { filename: fullPath });
  cache[fullPath] = exportsObj;
  return exportsObj;
}

const Sanitize = loadQmlModule("lib/Sanitize.js");
const Transforms = loadQmlModule("lib/Transforms.js");
const Store = loadQmlModule("lib/Store.js");

// Sanitize tests
const dirty = "hello\u202Eevil\u2066world\x00\x07\nnext";
assert.strictEqual(Sanitize.plainText(dirty, 0), "helloevilworld\nnext");
assert.strictEqual(Sanitize.oneLine("  a\n\tb   c  ", 0), "a b c");
assert.strictEqual(Sanitize.oneLine("abcdef", 4), "abc…");

const spacedPath = "/home/user/My Docs/photo #1%.png";
const uri = Sanitize.fileUri(spacedPath);
assert.strictEqual(uri, "file:///home/user/My%20Docs/photo%20%231%25.png");
assert.strictEqual(Sanitize.uriToPath(uri), spacedPath);
assert.strictEqual(Sanitize.uriToPath("file://localhost/tmp/test.txt"), "/tmp/test.txt");
assert.strictEqual(Sanitize.uriToPath("https://example.com"), "");

function assertEq(actual, expected, msg) {
  assert.strictEqual(JSON.stringify(actual), JSON.stringify(expected), msg);
}

const parsedUris = Sanitize.parseUriList("# comment\nfile:///tmp/a%20b.txt\n\nfile:///tmp/a%20b.txt\nfile:///tmp/c.png\n");
assertEq(parsedUris, ["/tmp/a b.txt", "/tmp/c.png"]);
assert.strictEqual(Sanitize.formatBytes(1536), "1.5 KB");
assert.strictEqual(Sanitize.relativeAge(100000 - 45000, 100000), "45s");

// Transforms tests
const secretSample = [
  "OPENAI=sk-proj-abcdefghijklmnopqrstuvwxyz123456",
  "GH=ghp_1234567890abcdefghijklmnop",
  "AWS=AKIAIOSFODNN7EXAMPLE",
  "AUTH=Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3OCJ9.signature12345",
  "MAIL=alice@example.org",
  "IP=192.168.1.42"
].join("\n");
const redacted = Transforms.redactSecrets(secretSample);
assert.ok(redacted.count >= 6, "expected >=6 redactions, got " + redacted.count);
assert.ok(!redacted.text.includes("sk-proj-"));
assert.ok(!redacted.text.includes("ghp_"));
assert.ok(!redacted.text.includes("AKIAIOSFODNN7EXAMPLE"));
assert.ok(!redacted.text.includes("alice@example.org"));
assert.ok(!redacted.text.includes("192.168.1.42"));
assert.ok(redacted.text.includes("[REDACTED_API_KEY]"));
assert.ok(redacted.text.includes("[REDACTED_EMAIL]"));

assertEq(Transforms.extractColors("bg #7aa2f7 border rgba(255, 0, 128, 0.5) #7aa2f7"), ["#7AA2F7", "rgba(255, 0, 128, 0.5)"]);
assert.strictEqual(Transforms.classifyText("https://omarchy.org/plugins"), "url");
assert.strictEqual(Transforms.classifyText("#7AA2F7"), "color");
assert.strictEqual(Transforms.classifyText('{"a":1}'), "json");
assert.strictEqual(Transforms.formatJson('{"a":1}').text, '{\n  "a": 1\n}');

// Store tests
let list = [];
list = Store.upsertItem(list, Store.makeTextItem("hello world", { nowMs: 1000 }), 50);
list = Store.upsertItem(list, Store.makeFileItem("/tmp/demo.png", { mime: "image/png", size: 2048, stashed: true, nowMs: 2000 }), 50);
list = Store.upsertItem(list, Store.makeFileItem("/tmp/notes.md", { size: 512, stashed: true, source: "drop", nowMs: 3000 }), 50);
assert.strictEqual(list.length, 3);

// Deduplicate keeps pinned/stashed and bumps to top
list = Store.toggleFlag(list, list[2].id, "pinned");
list = Store.upsertItem(list, Store.makeTextItem("hello world", { nowMs: 4000 }), 50);
assert.strictEqual(list.length, 3);
assert.strictEqual(list[0].text, "hello world");
assert.strictEqual(list[0].pinned, true);

assert.strictEqual(Store.filterItems(list, "shelf", "").length, 2);
assert.strictEqual(Store.filterItems(list, "images", "").length, 1);
assert.strictEqual(Store.filterItems(list, "all", "notes").length, 1);

const serialized = Store.serializeState(list, "left", 50);
const restored = Store.parseState(serialized);
assert.strictEqual(restored.shelfEdge, "left");
assert.strictEqual(restored.items.length, 3);

const clearedShelf = Store.clearShelf(list);
assert.strictEqual(Store.filterItems(clearedShelf, "shelf", "").length, 0);
console.log("JS unit assertions passed.");
EOF
pass "JS unit tests"

echo "==> 3. Shell helper & transform pipeline E2E tests"
CAPS=$("$ROOT_DIR/scripts/transform.sh" caps)
node -e 'const c=JSON.parse(process.argv[1]); if (typeof c.tesseract!=="boolean" || typeof c.magick!=="boolean") process.exit(1)' "$CAPS"
pass "transform.sh caps"

# Sensitive clipboard protection
SENSITIVE_OUT=$(printf 'super-secret-password' | CLIPBOARD_STATE=sensitive "$ROOT_DIR/scripts/clipboard-watch.sh" emit-text)
[[ -z "$SENSITIVE_OUT" ]] || fail "clipboard-watch.sh leaked sensitive clipboard data"
pass "clipboard-watch.sh skips CLIPBOARD_STATE=sensitive"

# stat-files --b64
STAT_B64=$(printf '%s\n%s\n' "$ROOT_DIR/manifest.json" "$ROOT_DIR/scripts" | base64 -w0)
STAT_JSON=$(printf '%s\n' "$STAT_B64" | "$ROOT_DIR/scripts/transform.sh" stat-files --b64)
node -e '
  const arr = JSON.parse(process.argv[1]);
  if (arr.length !== 2 || !arr[0].exists || arr[0].isDir || !arr[1].isDir) process.exit(1);
' "$STAT_JSON"
pass "transform.sh stat-files --b64"

# QR encode -> decode round-trip
if command -v qrencode >/dev/null 2>&1 && command -v zbarimg >/dev/null 2>&1; then
  QR_PAYLOAD="https://omarchy.org/omastash?test=1"
  QR_B64=$(printf '%s' "$QR_PAYLOAD" | base64 -w0)
  QR_JSON=$(printf '%s\n' "$QR_B64" | "$ROOT_DIR/scripts/transform.sh" qr-encode --b64)
  QR_PATH=$(jq -r '.path' <<<"$QR_JSON")
  [[ -f "$QR_PATH" && "$QR_PATH" == "$XDG_STATE_HOME/omastash/staging/"* ]] || fail "QR PNG not staged in staging/: $QR_PATH"
  DECODED=$("$ROOT_DIR/scripts/transform.sh" qr-decode "$QR_PATH")
  [[ "$DECODED" == "$QR_PAYLOAD" ]] || fail "QR round-trip mismatch: got '$DECODED'"
  pass "transform.sh qr-encode + qr-decode round-trip"
fi

# Image EXIF strip / WebP optimize + OCR
if command -v magick >/dev/null 2>&1; then
  SAMPLE_PNG="$TMP_DIR/sample.png"
  magick -size 420x120 xc:white -fill black -pointsize 42 -gravity center -annotate 0 "OMASTASH" \
    -set comment "SecretCameraGPS" "$SAMPLE_PNG"
  OPT_JSON=$("$ROOT_DIR/scripts/transform.sh" optimize "$SAMPLE_PNG")
  OPT_PATH=$(jq -r '.path' <<<"$OPT_JSON")
  [[ -f "$OPT_PATH" && "$OPT_PATH" == "$XDG_STATE_HOME/omastash/staging/"*.webp ]] || fail "optimize did not stage .webp in staging/: $OPT_PATH"
  if magick identify -verbose "$OPT_PATH" | grep -q "SecretCameraGPS"; then
    fail "optimize failed to strip metadata"
  fi
  pass "transform.sh optimize (EXIF/metadata strip + WebP)"

  if command -v tesseract >/dev/null 2>&1; then
    OCR_OUT=$("$ROOT_DIR/scripts/transform.sh" ocr "$SAMPLE_PNG")
    grep -qi "OMASTASH" <<<"$OCR_OUT" || fail "OCR output did not contain OMASTASH: $OCR_OUT"
    pass "transform.sh ocr"
  fi
fi

echo "==> 4. Private permissions, symlink safety & cache GC tests"
SEC_STATE="$TMP_DIR/sec_state"
mkdir -p "$SEC_STATE/omastash/images" "$SEC_STATE/omastash/transforms"
chmod 0755 "$SEC_STATE/omastash" "$SEC_STATE/omastash/images" "$SEC_STATE/omastash/transforms"

REF_IMG="$SEC_STATE/omastash/images/ref.png"
ORPHAN_IMG="$SEC_STATE/omastash/images/orphan.png"
BIG_TRANS="$SEC_STATE/omastash/transforms/big.webp"
EXT_USER_FILE="$TMP_DIR/user-photo.png"
printf 'refdata' >"$REF_IMG"
printf 'orphandata' >"$ORPHAN_IMG"
printf '012345678901234567890123456789' >"$BIG_TRANS"
printf 'keepme' >"$EXT_USER_FILE"
chmod 0644 "$REF_IMG" "$ORPHAN_IMG" "$BIG_TRANS"

STATE_JSON_B64=$(node -e '
  const payload = {
    version: 1,
    shelfEdge: "right",
    items: [
      { id: "1", kind: "image", path: process.argv[1], mime: "image/png", size: 7, pinned: true, stashed: true },
      { id: "2", kind: "image", path: process.argv[2], mime: "image/webp", size: 30, pinned: false, stashed: false },
      { id: "3", kind: "file", path: process.argv[3], mime: "image/png", size: 6, pinned: false, stashed: true }
    ]
  };
  process.stdout.write(Buffer.from(JSON.stringify(payload)).toString("base64"));
' "$REF_IMG" "$BIG_TRANS" "$EXT_USER_FILE")

printf '%s\n' "$STATE_JSON_B64" | XDG_STATE_HOME="$SEC_STATE" "$ROOT_DIR/scripts/transform.sh" save-state --b64
[[ "$(stat -c '%a' "$SEC_STATE/omastash")" == "700" ]] || fail "state dir not migrated to 700"
[[ "$(stat -c '%a' "$SEC_STATE/omastash/images")" == "700" ]] || fail "images dir not migrated to 700"
[[ "$(stat -c '%a' "$SEC_STATE/omastash/transforms")" == "700" ]] || fail "transforms dir not migrated to 700"
[[ "$(stat -c '%a' "$SEC_STATE/omastash/staging")" == "700" ]] || fail "staging dir not created as 700"
[[ "$(stat -c '%a' "$SEC_STATE/omastash/state.json")" == "600" ]] || fail "state.json not 600"
[[ "$(stat -c '%a' "$REF_IMG")" == "600" ]] || fail "cached image not migrated to 600"
pass "private 0700/0600 migration & save-state"

# Staged clipboard image survives strict save-and-gc of older state, then promotes on commit
EMIT_JSON=$(printf 'fake-png-bytes-12345' | XDG_STATE_HOME="$SEC_STATE" "$ROOT_DIR/scripts/clipboard-watch.sh" emit-image image/png)
STAGED_IMG=$(jq -r '.path' <<<"$EMIT_JSON")
[[ -f "$STAGED_IMG" && "$STAGED_IMG" == "$SEC_STATE/omastash/staging/img-"*.png ]] || fail "emit-image did not stage outside images/: $STAGED_IMG"
[[ "$(stat -c '%a' "$STAGED_IMG")" == "600" ]] || fail "staged image not 600"
# Run strict save-and-gc WITHOUT the new image in state.json -> staged image must survive
printf '%s\n' "$STATE_JSON_B64" | XDG_STATE_HOME="$SEC_STATE" "$ROOT_DIR/scripts/transform.sh" save-and-gc --b64 >/dev/null
[[ -f "$STAGED_IMG" ]] || fail "strict save-and-gc deleted staged image before its reference was committed"
# Now commit a state referencing STAGED_IMG -> promoted atomically into images/
COMMIT_STAGED_B64=$(node -e '
  const payload = {
    version: 1,
    shelfEdge: "right",
    items: [
      { id: "1", kind: "image", path: process.argv[1], mime: "image/png", size: 7, pinned: true, stashed: true },
      { id: "2", kind: "image", path: process.argv[2], mime: "image/webp", size: 30, pinned: false, stashed: false },
      { id: "3", kind: "file", path: process.argv[3], mime: "image/png", size: 6, pinned: false, stashed: true },
      { id: "5", kind: "image", path: process.argv[4], mime: "image/png", size: 19, pinned: true, stashed: true }
    ]
  };
  process.stdout.write(Buffer.from(JSON.stringify(payload)).toString("base64"));
' "$REF_IMG" "$BIG_TRANS" "$EXT_USER_FILE" "$STAGED_IMG")
PROMOTE_OUT=$(printf '%s\n' "$COMMIT_STAGED_B64" | XDG_STATE_HOME="$SEC_STATE" "$ROOT_DIR/scripts/transform.sh" save-and-gc --b64)
PROMOTED_IMG=$(jq -r --arg k "$STAGED_IMG" '.promoted[$k] // ""' <<<"$PROMOTE_OUT")
[[ ! -e "$STAGED_IMG" && -f "$PROMOTED_IMG" && "$PROMOTED_IMG" == "$SEC_STATE/omastash/images/"*.png ]] || fail "staged image not promoted to images/: $PROMOTE_OUT"
pass "staged image survives strict gc and promotes atomically under lock"

# Orphan sweep (older than 5s in startup gc) & external user file preservation
touch -d '10 seconds ago' "$ORPHAN_IMG"
GC_OUT=$(XDG_STATE_HOME="$SEC_STATE" "$ROOT_DIR/scripts/transform.sh" gc)
[[ ! -e "$ORPHAN_IMG" ]] || fail "orphan image was not deleted by gc"
[[ -f "$REF_IMG" && -f "$BIG_TRANS" ]] || fail "referenced cache files were deleted prematurely"
[[ -f "$EXT_USER_FILE" ]] || fail "external user file must never be deleted by gc"
pass "reference-aware orphan GC"

# Atomic save-and-gc + concurrent lock serialization (no lost newly stashed item)
NEW_IMG="$SEC_STATE/omastash/images/new-item.png"
printf 'newimg' >"$NEW_IMG"
chmod 0600 "$NEW_IMG"
NEW_STATE_B64=$(node -e '
  const payload = {
    version: 1,
    shelfEdge: "right",
    items: [
      { id: "1", kind: "image", path: process.argv[1], mime: "image/png", size: 7, pinned: true, stashed: true },
      { id: "2", kind: "image", path: process.argv[2], mime: "image/webp", size: 30, pinned: false, stashed: false },
      { id: "3", kind: "file", path: process.argv[3], mime: "image/png", size: 6, pinned: false, stashed: true },
      { id: "4", kind: "image", path: process.argv[4], mime: "image/png", size: 6, pinned: true, stashed: true }
    ]
  };
  process.stdout.write(Buffer.from(JSON.stringify(payload)).toString("base64"));
' "$REF_IMG" "$BIG_TRANS" "$EXT_USER_FILE" "$NEW_IMG")

XDG_STATE_HOME="$SEC_STATE" "$ROOT_DIR/scripts/transform.sh" gc >/dev/null &
pid_gc=$!
printf '%s\n' "$NEW_STATE_B64" | XDG_STATE_HOME="$SEC_STATE" "$ROOT_DIR/scripts/transform.sh" save-and-gc --b64 >/dev/null
wait "$pid_gc"
[[ -f "$NEW_IMG" ]] || fail "newly stashed image was lost during concurrent gc"
node -e '
  const fs = require("fs");
  const st = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  if (!st.items.some(it => it.path === process.argv[2])) process.exit(1);
' "$SEC_STATE/omastash/state.json" "$NEW_IMG" || fail "newly stashed item was lost from state.json"
pass "save-and-gc + flock prevents concurrent data loss"

# Aggregate byte budget enforcement (evicts unpinned BIG_TRANS, keeps pinned REF_IMG)
GC_BUDGET_OUT=$(XDG_STATE_HOME="$SEC_STATE" OMASTASH_MAX_CACHE_BYTES=15 "$ROOT_DIR/scripts/transform.sh" gc)
[[ ! -e "$BIG_TRANS" ]] || fail "over-budget unpinned transform file was not evicted"
[[ -f "$REF_IMG" ]] || fail "pinned image under budget was evicted"
node -e '
  const fs = require("fs");
  const st = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  if (st.items.some(it => it.path === process.argv[2])) process.exit(1);
' "$SEC_STATE/omastash/state.json" "$BIG_TRANS" || fail "evicted cache path not pruned from state.json"
pass "bounded cache budget eviction & state.json sync"

# Symlink rejection
SYM_STATE="$TMP_DIR/sym_state"
mkdir -p "$SYM_STATE/omastash"
ln -s "$EXT_USER_FILE" "$SYM_STATE/omastash/state.json"
if XDG_STATE_HOME="$SYM_STATE" "$ROOT_DIR/scripts/transform.sh" gc >/dev/null 2>&1; then
  fail "symlink state.json was not rejected"
fi
pass "symlink state.json rejected"

# 1) Promotion error on one item never drops references of later items, and corrupt state fails closed
PROMO_ERR_STATE="$TMP_DIR/promo_err_state"
mkdir -p "$PROMO_ERR_STATE/omastash/images" "$PROMO_ERR_STATE/omastash/staging"
BAD_STAGED="$PROMO_ERR_STATE/omastash/staging/img-blocked.png"
mkdir -p "$PROMO_ERR_STATE/omastash/images/blocked.png"  # directory at dest causes os.replace IsADirectoryError
printf 'staged-bytes' >"$BAD_STAGED"
LATER_REF="$PROMO_ERR_STATE/omastash/images/later-keep.png"
printf 'keep-this-image' >"$LATER_REF"
chmod 0600 "$BAD_STAGED" "$LATER_REF"
PROMO_ERR_B64=$(node -e '
  const payload = {
    version: 1,
    shelfEdge: "right",
    items: [
      { id: "p1", kind: "image", path: process.argv[1], mime: "image/png", size: 12, pinned: true, stashed: true },
      { id: "p2", kind: "image", path: process.argv[2], mime: "image/png", size: 15, pinned: false, stashed: false }
    ]
  };
  process.stdout.write(Buffer.from(JSON.stringify(payload)).toString("base64"));
' "$BAD_STAGED" "$LATER_REF")
printf '%s\n' "$PROMO_ERR_B64" | XDG_STATE_HOME="$PROMO_ERR_STATE" "$ROOT_DIR/scripts/transform.sh" save-and-gc --b64 >/dev/null
[[ -f "$LATER_REF" ]] || fail "promotion error caused later referenced image to be deleted"
rmdir "$PROMO_ERR_STATE/omastash/images/blocked.png"

printf '{corrupt json' >"$PROMO_ERR_STATE/omastash/state.json"
if XDG_STATE_HOME="$PROMO_ERR_STATE" "$ROOT_DIR/scripts/transform.sh" gc >/dev/null 2>&1; then
  fail "corrupt state.json did not fail closed"
fi
[[ -f "$LATER_REF" ]] || fail "corrupt state.json gc deleted referenced image"
pass "all references collected before gc & fail-closed on invalid state.json"

# 2) Staging budget enforced BEFORE staging (both byte and file limits across images + transforms + staging)
STG_BUDGET_STATE="$TMP_DIR/stg_budget_state"
for i in 1 2 3; do
  printf '1234567890-%d' "$i" | XDG_STATE_HOME="$STG_BUDGET_STATE" OMASTASH_MAX_CACHE_BYTES=26 OMASTASH_MAX_CACHE_FILES=2 \
    "$ROOT_DIR/scripts/clipboard-watch.sh" emit-image image/png >/dev/null
done
STG_COUNT=$(find "$STG_BUDGET_STATE/omastash/staging" "$STG_BUDGET_STATE/omastash/images" "$STG_BUDGET_STATE/omastash/transforms" -type f | wc -l)
STG_BYTES=$(find "$STG_BUDGET_STATE/omastash/staging" "$STG_BUDGET_STATE/omastash/images" "$STG_BUDGET_STATE/omastash/transforms" -type f -printf '%s\n' | awk '{s+=$1} END{print s+0}')
[[ "$STG_COUNT" -le 2 && "$STG_BYTES" -le 26 ]] || fail "staging budget exceeded: files=$STG_COUNT bytes=$STG_BYTES"
# Oversized single image (> MAX_CACHE_BYTES) is skipped without staging
OVER_OUT=$(printf '012345678901234567890123456789' | XDG_STATE_HOME="$STG_BUDGET_STATE" OMASTASH_MAX_CACHE_BYTES=26 OMASTASH_MAX_CACHE_FILES=2 \
  "$ROOT_DIR/scripts/clipboard-watch.sh" emit-image image/png)
[[ -z "$OVER_OUT" ]] || fail "oversized image should not be staged"
pass "staging enforces aggregate byte and file budget before staging"

# 3) Single resolved XDG_STATE_HOME path + protect & migrate legacy state before loading
LEGACY_HOME="$TMP_DIR/legacy_home"
LEGACY_DIR="$LEGACY_HOME/.local/state/omastash"
NEW_XDG="$TMP_DIR/new_xdg"
mkdir -p "$LEGACY_DIR/images"
chmod 0755 "$LEGACY_DIR" "$LEGACY_DIR/images"
LEGACY_IMG="$LEGACY_DIR/images/old.png"
printf 'legacy-img-bytes' >"$LEGACY_IMG"
chmod 0644 "$LEGACY_IMG"
node -e '
  const fs = require("fs");
  const st = {
    version: 1,
    shelfEdge: "left",
    items: [{ id: "leg1", kind: "image", path: process.argv[1], mime: "image/png", size: 16, pinned: true, stashed: true }]
  };
  fs.writeFileSync(process.argv[2], JSON.stringify(st, null, 2) + "\n", { mode: 0o644 });
' "$LEGACY_IMG" "$LEGACY_DIR/state.json"

LOAD_JSON=$(HOME="$LEGACY_HOME" XDG_STATE_HOME="$NEW_XDG" "$ROOT_DIR/scripts/transform.sh" load-and-gc)
[[ "$(stat -c '%a' "$LEGACY_DIR")" == "700" ]] || fail "legacy state dir not hardened to 700"
[[ "$(stat -c '%a' "$LEGACY_DIR/images")" == "700" ]] || fail "legacy images dir not hardened to 700"
[[ ! -e "$LEGACY_DIR/state.json" && ! -e "$LEGACY_IMG" ]] || fail "legacy state/image were not migrated away from old dir"
[[ "$(stat -c '%a' "$NEW_XDG/omastash")" == "700" ]] || fail "new XDG_STATE_HOME dir not 700"
[[ "$(stat -c '%a' "$NEW_XDG/omastash/state.json")" == "600" ]] || fail "migrated state.json not 600"
[[ "$(stat -c '%a' "$NEW_XDG/omastash/images/old.png")" == "600" ]] || fail "migrated image not 600"
node -e '
  const res = JSON.parse(process.argv[1]);
  const expectedPath = process.argv[2];
  if (!res.state || res.state.shelfEdge !== "left" || res.state.items.length !== 1 || res.state.items[0].path !== expectedPath) {
    process.exit(1);
  }
' "$LOAD_JSON" "$NEW_XDG/omastash/images/old.png" || fail "load-and-gc did not return migrated state/paths"
grep -q 'Quickshell.env("XDG_STATE_HOME")' "$ROOT_DIR/Service.qml" || fail "Service.qml missing XDG_STATE_HOME resolution"

# Retry recovery: if a legacy file was already copied/moved to dst before interruption,
# retry still rewrites its path to dst and preserves it.
RETRY_HOME="$TMP_DIR/retry_home"
RETRY_OLD_DIR="$RETRY_HOME/.local/state/omastash"
RETRY_NEW_XDG="$TMP_DIR/retry_xdg"
mkdir -p "$RETRY_OLD_DIR/images" "$RETRY_NEW_XDG/omastash/images"
RETRY_OLD_IMG="$RETRY_OLD_DIR/images/partial.png"
RETRY_DST_IMG="$RETRY_NEW_XDG/omastash/images/partial.png"
printf 'already-moved' >"$RETRY_DST_IMG"
chmod 0644 "$RETRY_DST_IMG"
node -e '
  const fs = require("fs");
  const st = {
    version: 1,
    shelfEdge: "right",
    items: [{ id: "r1", kind: "image", path: process.argv[1], mime: "image/png", size: 13, pinned: true, stashed: true }]
  };
  fs.writeFileSync(process.argv[2], JSON.stringify(st, null, 2) + "\n", { mode: 0o644 });
' "$RETRY_OLD_IMG" "$RETRY_OLD_DIR/state.json"
RETRY_LOAD=$(HOME="$RETRY_HOME" XDG_STATE_HOME="$RETRY_NEW_XDG" "$ROOT_DIR/scripts/transform.sh" load-and-gc)
[[ -f "$RETRY_DST_IMG" && "$(stat -c '%a' "$RETRY_DST_IMG")" == "600" ]] || fail "already-moved legacy image missing or wrong mode"
node -e '
  const res = JSON.parse(process.argv[1]);
  if (res.state.items.length !== 1 || res.state.items[0].path !== process.argv[2]) process.exit(1);
' "$RETRY_LOAD" "$RETRY_DST_IMG" || fail "retry migration did not recover already-moved path"

# Linked destination subdirectory must be rejected before copying or chmodding outside state tree
SYM_DST_HOME="$TMP_DIR/sym_dst_home"
SYM_DST_OLD="$SYM_DST_HOME/.local/state/omastash"
SYM_DST_NEW="$TMP_DIR/sym_dst_xdg"
OUTSIDE_DIR="$TMP_DIR/outside_target"
mkdir -p "$SYM_DST_OLD/images" "$SYM_DST_NEW/omastash" "$OUTSIDE_DIR"
chmod 0755 "$OUTSIDE_DIR"
printf 'secret-legacy' >"$SYM_DST_OLD/images/escape.png"
node -e '
  const fs = require("fs");
  const st = { version: 1, shelfEdge: "right", items: [{ id: "s1", kind: "image", path: process.argv[1], mime: "image/png", size: 13, pinned: true, stashed: true }] };
  fs.writeFileSync(process.argv[2], JSON.stringify(st, null, 2) + "\n", { mode: 0o600 });
' "$SYM_DST_OLD/images/escape.png" "$SYM_DST_OLD/state.json"
ln -s "$OUTSIDE_DIR" "$SYM_DST_NEW/omastash/images"
if HOME="$SYM_DST_HOME" XDG_STATE_HOME="$SYM_DST_NEW" "$ROOT_DIR/scripts/transform.sh" load-and-gc >/dev/null 2>&1; then
  fail "symlinked destination images directory was not rejected"
fi
[[ ! -e "$OUTSIDE_DIR/escape.png" && "$(stat -c '%a' "$OUTSIDE_DIR")" == "755" ]] || fail "migration escaped through symlinked destination dir"
pass "single XDG_STATE_HOME path + protect & migrate legacy state before load"

# 4) Automatic capture budget preserves pinned & stashed entries
PIN_BUDGET_HOME="$TMP_DIR/pin_budget_home"
PIN_BUDGET_STATE="$TMP_DIR/pin_budget_xdg"
mkdir -p "$PIN_BUDGET_HOME/.local/state" "$PIN_BUDGET_STATE/omastash/images"
PIN_IMG="$PIN_BUDGET_STATE/omastash/images/pin.png"
STASH_IMG="$PIN_BUDGET_STATE/omastash/images/stash.png"
HIST_IMG="$PIN_BUDGET_STATE/omastash/images/hist.png"
printf '123456789012' >"$PIN_IMG"
printf 'abcdefghijkl' >"$STASH_IMG"
printf '0123456789' >"$HIST_IMG"
chmod 0600 "$PIN_IMG" "$STASH_IMG" "$HIST_IMG"
PIN_STATE_B64=$(node -e '
  const payload = {
    version: 1,
    shelfEdge: "right",
    items: [
      { id: "1", kind: "image", path: process.argv[1], mime: "image/png", size: 12, pinned: true, stashed: false },
      { id: "2", kind: "image", path: process.argv[2], mime: "image/png", size: 12, pinned: false, stashed: true },
      { id: "3", kind: "image", path: process.argv[3], mime: "image/png", size: 10, pinned: false, stashed: false }
    ]
  };
  process.stdout.write(Buffer.from(JSON.stringify(payload)).toString("base64"));
' "$PIN_IMG" "$STASH_IMG" "$HIST_IMG")
printf '%s\n' "$PIN_STATE_B64" | HOME="$PIN_BUDGET_HOME" XDG_STATE_HOME="$PIN_BUDGET_STATE" "$ROOT_DIR/scripts/transform.sh" save-state --b64

# Case A: Enough room once unpinned HIST_IMG (10B) is evicted; pinned + stashed (24B) + incoming (10B) = 34B <= 36B
CAP_A=$(printf 'newcap1234' | HOME="$PIN_BUDGET_HOME" XDG_STATE_HOME="$PIN_BUDGET_STATE" OMASTASH_MAX_CACHE_BYTES=36 OMASTASH_MAX_CACHE_FILES=3 \
  "$ROOT_DIR/scripts/clipboard-watch.sh" emit-image image/png)
[[ -n "$CAP_A" && ! -e "$HIST_IMG" && -f "$PIN_IMG" && -f "$STASH_IMG" ]] || fail "capture did not evict unpinned while keeping pinned/stashed"

# Case B: Budget too small even without unpinned items (24B protected + 10B incoming > 28B) -> skip capture, keep pinned/stashed
CAP_B=$(printf 'blockedcap' | HOME="$PIN_BUDGET_HOME" XDG_STATE_HOME="$PIN_BUDGET_STATE" OMASTASH_MAX_CACHE_BYTES=28 OMASTASH_MAX_CACHE_FILES=3 \
  "$ROOT_DIR/scripts/clipboard-watch.sh" emit-image image/png)
[[ -z "$CAP_B" && -f "$PIN_IMG" && -f "$STASH_IMG" ]] || fail "automatic capture evicted pinned/stashed entry or exceeded budget"
pass "automatic capture preserves pinned and stashed entries at cache limit"

echo "ALL TESTS PASSED."

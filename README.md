<div align="center">

# OmaStash

**Cross-workspace Drop Shelf & Smart Clipboard Studio for [Omarchy](https://omarchy.org).**

Drag files, screenshots, and snippets across Hyprland workspaces, search your clipboard history, and run local zero-cloud transforms (OCR, EXIF strip, QR, secret redaction) — natively inside `omarchy-shell`.

[![Omarchy Quattro](https://img.shields.io/badge/Omarchy-4%20Quattro-7aa2f7?style=flat-square)](https://omarchy.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-9ece6a?style=flat-square)](LICENSE)

</div>

---

## Why OmaStash

In a tiling window manager like Hyprland, dragging a file from a file manager on Workspace 1 into Slack, Discord, or a browser on Workspace 4 is awkward. Meanwhile, pasting screenshots or terminal snippets often leaks EXIF metadata, API keys, or requires opening another tool just to grab text from an image.

**OmaStash** solves both in one native Quickshell plugin:

1. **Floating Edge Drop Shelf (`Dropover` for Hyprland):** Drag files, images, URLs, or text onto the screen-edge shelf (or onto the bar icon), switch to any workspace, and drag individual items — or the entire **Drag All** bundle — straight into your target app.
2. **Smart Clipboard Studio:** A fast, theme-synced fullscreen overlay with fuzzy filtering, category tabs (`Shelf`, `All`, `Images`, `Files`, `Text`, `Pinned`), image previews, clickable color swatches, and keyboard-first shortcuts.
3. **Local, Offline Smart Transforms:**
   - **OCR** — Extract text from any stashed or copied image (`tesseract`).
   - **Strip EXIF / WebP** — Remove camera/GPS metadata and convert to compact WebP (`magick`).
   - **Redact Secrets & PII** — One-click local redaction for `sk-...` API keys, GitHub tokens, AWS keys, JWTs, Bearer headers, emails, and RFC1918 private IPs.
   - **QR Encode & Decode** — Turn any snippet/URL into a scannable QR PNG (`qrencode`) or decode a QR screenshot (`zbarimg`).
   - **JSON Pretty-Print & Color Swatches** — Auto-detected inline formatting and click-to-copy hex swatches.

---

## Follows Your Omarchy Theme

OmaStash reads `qs.Commons` surface tokens (`Commons.Color.menu.*`, `Commons.Color.accent`, `Style.font.*`, `Style.cornerRadius`, `Style.gapsOut`) directly from the running shell. Switching themes via `omarchy theme set` updates the shelf, studio overlay, and bar widget immediately.

---

## Install

Requires Omarchy 4 (Quattro / `omarchy-shell`) and `wl-clipboard` (`wl-copy` / `wl-paste`).

```bash
omarchy plugin add https://github.com/datbuiquoc035/omastash.git --enable
```

Optional CLI tools unlock extra transforms in the Studio action bar (missing tools gracefully disable only their button):

```bash
sudo pacman -S tesseract imagemagick qrencode zbar
```

### Optional Hyprland Keybindings

OmaStash never edits your Hyprland config automatically. To summon the Shelf or Studio from anywhere, add these lines to `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + SHIFT + S", "OmaStash Shelf", "omarchy-shell omastash toggleShelf")
o.bind("SUPER + SHIFT + V", "OmaStash Studio", "omarchy-shell shell toggle io.github.datbuiquoc035.omastash")
```

### Remove

```bash
omarchy plugin remove io.github.datbuiquoc035.omastash
```

Saved shelf/history items and cached transforms live in `~/.local/state/omastash/`; delete that folder if you want a complete wipe.

---

## Usage & Controls

### Bar Widget & Edge Shelf

| Input | Action |
|---|---|
| **Left-click** bar icon | Toggle floating Edge Shelf |
| **Right-click** bar icon | Toggle Smart Clipboard Studio overlay |
| **Middle-click** bar icon | Stash current clipboard onto the Shelf |
| **Drop** files / URLs / text on bar icon or Shelf | Immediately stage onto the Shelf |
| **Drag** any item row (or **Drag all**) | Wayland `text/uri-list` / `text/plain` drag-out to any app across workspaces |

### Studio Overlay Keymap

| Key | Action |
|---|---|
| Type anything | Filter across titles, text, paths, and MIME types |
| `Tab` / `Shift+Tab` | Switch category (`Shelf`, `All`, `Images`, `Files`, `Text`, `Pinned`) |
| `↑` / `↓` or `Ctrl+K` / `Ctrl+J` | Move selection |
| `Enter` | Copy selected item and close |
| `Shift+Enter` | Send selected item to the Shelf |
| `Ctrl+1`–`Ctrl+9` | Quick-copy item 1–9 and close |
| `Ctrl+S` | Toggle Shelf state on selected item |
| `Ctrl+P` | Pin / unpin selected item |
| `Ctrl+R` | Redact secrets & PII in selected text and copy |
| `Del` or `Ctrl+D` | Remove selected item |
| `Esc` | Clear active filter, or close Studio |

### Shell IPC

```bash
omarchy-shell omastash toggleShelf
omarchy-shell omastash openStudio
omarchy-shell omastash stashClipboard
omarchy-shell omastash clearShelf
omarchy-shell omastash status
```

---

## Security & Privacy

Omarchy plugins run inside `omarchy-shell` with your user permissions, so OmaStash keeps its footprint small and transparent:

* **100% Local & Offline:** Zero network calls, zero telemetry, zero cloud APIs.
* **Sensitive Clipboard Protection:** `scripts/clipboard-watch.sh` skips any copy flagged with `CLIPBOARD_STATE=sensitive` or `x-kde-passwordManagerHint`.
* **No Secrets in `argv`:** Clipboard text, URIs, and QR payloads travel over base64-encoded stdin (`scripts/transform.sh --b64`), never command-line arguments visible in `ps`.
* **UI Text Sanitization:** `lib/Sanitize.js` strips Unicode bidirectional override characters (`U+200E`–`U+2069`) and control codes before rendering in `Text.PlainText` sinks.
* **Clean Process Lifecycle:** `wl-paste --watch` workers run under `setpriv --pdeathsig TERM` with `trap` cleanup and `timeout` bounds so no orphan processes remain when disabled.

---

## Architecture & Testing

```text
omastash/
├── manifest.json              # Omarchy schemaVersion 1 (service + overlay + bar-widget)
├── Service.qml                # State persistence, clipboard watch, IPC, ShelfWindow host
├── Overlay.qml                # Fullscreen Smart Clipboard Studio overlay
├── BarWidget.qml              # Bar icon, count badge, and direct drop target
├── ui/
│   ├── ShelfWindow.qml        # Floating edge Dropover shelf (DropArea + Drag.Automatic)
│   ├── ItemCard.qml           # Unified draggable item card
│   └── ActionBar.qml          # Context-aware local transform buttons
├── lib/
│   ├── Sanitize.js            # Bidi/control-char stripping, file:// URI helpers, formatting
│   ├── Transforms.js          # Secret/PII redaction, color extraction, JSON formatter
│   └── Store.js               # Pure JS state store, deduplication, filtering, serialization
├── scripts/
│   ├── clipboard-watch.sh     # Event-driven wl-paste --watch & sensitive-data filter
│   └── transform.sh           # Audited local wrapper for OCR, EXIF strip, QR, wl-copy
└── tests/
    └── run.sh                 # Manifest validation, JS unit tests, and transform E2E tests
```

Run the automated test suite locally:

```bash
./tests/run.sh
```

### Before Submitting to the Omarchy Marketplace

To add a visual preview for `plugins.omarchy.org` (recommended for Top 100 selection):
1. Enable locally: `omarchy plugin add /home/qdot/Work/omastash --enable`
2. Capture a `16:10` screenshot showing the Edge Shelf + Studio Overlay together and save it as `preview.png` in the repo root.
3. Add a multi-theme collage in `assets/` to showcase automatic Omarchy theme tracking.

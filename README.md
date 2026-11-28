# OmaStash

A cross-workspace drop shelf and clipboard studio for Omarchy 4. Stage files, images, and text on a screen-edge shelf while moving between Hyprland workspaces, browse clipboard history, and run local transforms without leaving the shell.

![OmaStash Studio](preview.png)

- **Edge shelf**: drop files, images, URLs, or text onto the shelf or the bar icon, switch workspaces, and drag items back out individually or together as one `text/uri-list` bundle.
- **Clipboard studio**: filter history across Shelf, All, Images, Files, Text, and Pinned tabs with image previews and clickable color swatches.
- **Local transforms**: OCR, EXIF stripping and WebP conversion, secret and PII redaction, QR encoding and decoding, and JSON formatting.
- **Follows your theme**: reads Omarchy's active menu palette, border style, spacing, and font tokens so `omarchy theme set` updates every surface immediately.

## Install

Requires Omarchy 4 (Quattro / `omarchy-shell`), `wl-clipboard`, `jq`, `python3`, `file`, and `xdg-utils` (`xdg-open`).

```sh
omarchy plugin add https://github.com/datbuiquoc035/OmaStash.git --enable
```

Optional CLI packages enable extra buttons in the studio action bar (anything missing stays disabled):

```sh
sudo pacman -S tesseract imagemagick qrencode zbar
```

Optional Hyprland bindings in `~/.config/hypr/bindings.lua` (OmaStash never writes this file):

```lua
o.bind("SUPER + SHIFT + S", "OmaStash Shelf", "omarchy-shell omastash toggleShelf")
o.bind("SUPER + SHIFT + V", "OmaStash Studio", "omarchy-shell shell toggle io.github.datbuiquoc035.omastash")
```

## The shelf

Left-click the OmaStash icon in the bar to open the floating shelf, or drag files straight onto the bar icon to stash them immediately. Right-click opens the studio, and middle-click stashes whatever is currently in your clipboard.

The shelf stays anchored to the right or left edge across Hyprland workspace changes. Drag any row out into a browser, chat app, or file manager, or grab the **Drag all** bar at the top to drop every staged file at once. Hovering a row reveals quick copy and unshelf buttons, and the arrow button in the header flips the shelf between screen edges.

## The studio

The fullscreen studio opens centered over the active monitor. Start typing to filter across titles, text bodies, file paths, and MIME types; any color literals found in text appear as clickable hex chips above the preview.

| Key | Action |
|---|---|
| `Tab` / `Shift+Tab` | Switch category (`Shelf`, `All`, `Images`, `Files`, `Text`, `Pinned`) |
| `Up` / `Down` or `Ctrl+K` / `Ctrl+J` | Move selection |
| `Enter` | Copy selected item and close |
| `Shift+Enter` | Send selected item to the shelf |
| `Ctrl+1` to `Ctrl+9` | Copy item 1 through 9 and close |
| `Ctrl+S` | Add or remove selected item from the shelf |
| `Ctrl+P` | Pin or unpin selected item |
| `Ctrl+R` | Redact secrets and PII in selected text and copy |
| `Delete` or `Ctrl+D` | Delete selected item |
| `Escape` | Clear filter, or close the studio |

## Transforms

Every transform runs locally on the selected item and stashes its output onto the shelf:

- **OCR** (`tesseract`): extracts text from an image and copies it to the clipboard.
- **Strip EXIF / WebP** (`magick`): strips image metadata, applies orientation, and saves a WebP copy under `~/.local/state/omastash/transforms/`.
- **Redact Secrets**: runs in QML JS (`lib/Transforms.js`) to mask AWS keys (`AKIA...`/`ASIA...`), GitHub tokens, `sk-...` API keys, JWTs, `Bearer`/`Basic` auth headers, email addresses, and RFC1918 private IPs, then copies the masked text.
- **Make QR / Decode QR** (`qrencode` / `zbarimg`): turns text into a stashed QR PNG or reads the payload out of a QR screenshot.
- **Pretty JSON**: formats valid JSON objects or arrays with 2-space indentation.

## What it runs

OmaStash runs inside `omarchy-shell` with your user account and makes no network requests.

- Clipboard capture uses `wl-paste --watch` under `setpriv --pdeathsig TERM` in `scripts/clipboard-watch.sh`, so watchers exit when the shell stops.
- Copies marked with `CLIPBOARD_STATE=sensitive` or the `x-kde-passwordManagerHint` MIME type are ignored.
- Text, URIs, and QR payloads pass to `scripts/transform.sh` as base64 on stdin (`--b64`), never in process arguments (`argv`).
- Displayed text is stripped of Unicode bidirectional overrides (`U+200E` to `U+2069`) and control characters in `lib/Sanitize.js` and rendered with `Text.PlainText`.
- Persistent shelf state and cached images live under `~/.local/state/omastash/`.

## IPC

```sh
omarchy-shell omastash toggleShelf
omarchy-shell omastash openStudio
omarchy-shell omastash stashClipboard
omarchy-shell omastash clearShelf
omarchy-shell omastash status
```

## Remove

```sh
omarchy plugin remove io.github.datbuiquoc035.omastash
```

To delete saved history and cached images as well:

```sh
rm -rf ~/.local/state/omastash
```

## Tests

```sh
./tests/run.sh
```

Runs `omarchy plugin validate`, checks script permissions and `bash -n` syntax, executes Node unit tests for `lib/Sanitize.js`, `lib/Transforms.js`, and `lib/Store.js`, and tests `scripts/clipboard-watch.sh` and `scripts/transform.sh` end to end in a temporary state directory.

## Credits

- [Dropover](https://dropoverapp.com/) for the floating drag-and-drop shelf idea.
- [Omarchy](https://omarchy.org) (`omarchy-shell` and the built-in `omarchy.clipboard` plugin) for the Quattro plugin architecture, theme tokens, and sensitive-clipboard filter pattern.
- [Downloads](https://github.com/KirklandGee/omarchy-downloads) by Kirkland Gee for the Quickshell `Drag.Automatic` (`text/uri-list`) drag-out pattern.
- **Ledge** (`bylund.ledge`) for pioneering the bar drop-zone idea in the Omarchy plugin catalog.

## License

[MIT](LICENSE)

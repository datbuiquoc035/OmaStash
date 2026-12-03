import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "lib/Sanitize.js" as Sanitize
import "lib/Transforms.js" as Transforms
import "lib/Store.js" as Store
import "ui"

Item {
  id: root

  property var shell: null
  property var manifest: null
  property string omarchyPath: ""

  readonly property string pluginId: (manifest && manifest.id) || "io.github.datbuiquoc035.omastash"
  readonly property string pluginDir: String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "").replace(/\/$/, "")
  readonly property string watchScript: pluginDir + "/scripts/clipboard-watch.sh"
  readonly property string transformScript: pluginDir + "/scripts/transform.sh"
  readonly property string xdgStateHome: Quickshell.env("XDG_STATE_HOME")
  readonly property string statePath: (xdgStateHome ? xdgStateHome : (Quickshell.env("HOME") + "/.local/state")) + "/omastash/state.json"

  property var items: []
  property bool shelfVisible: false
  property string shelfEdge: "right"
  property int historyLimit: 200
  property string busyAction: ""
  property string statusMessage: ""
  property var caps: ({
    tesseract: false,
    magick: false,
    qrencode: false,
    zbarimg: false,
    wl_copy: false
  })

  readonly property var shelfItems: Store.filterItems(items, "shelf", "")
  readonly property int shelfCount: shelfItems.length
  readonly property int totalCount: items.length

  function utf8ToBase64(text) {
    return Qt.btoa(unescape(encodeURIComponent(String(text || ""))))
  }

  function setStatus(msg) {
    statusMessage = Sanitize.oneLine(msg, 120)
    if (statusMessage) statusClearTimer.restart()
  }

  property bool startupGcDone: false

  function saveState() {
    saveStateProc.enqueue(Store.serializeState(items, shelfEdge, historyLimit))
  }

  function loadState(raw) {
    var parsed = Store.parseState(raw)
    items = parsed.items
    if (parsed.shelfEdge === "left" || parsed.shelfEdge === "right") {
      shelfEdge = parsed.shelfEdge
    }
  }

  function startWatchers() {
    if (!initialSnapshotProc.running) initialSnapshotProc.running = true
    if (!watchProc.running) watchProc.running = true
  }

  function applyGcResult(rawText, applyRemovals) {
    try {
      var res = JSON.parse(rawText || "{}")
      var promoted = (res.promoted && typeof res.promoted === "object") ? res.promoted : ({})
      var removed = (applyRemovals && Array.isArray(res.removed)) ? res.removed : []
      var removedMap = ({})
      for (var i = 0; i < removed.length; i++) removedMap[removed[i]] = true

      var next = []
      var changed = false
      for (var j = 0; j < root.items.length; j++) {
        var it = root.items[j]
        if (!it) continue
        var curPath = it.path
        if (curPath && promoted[curPath]) {
          it = Object.assign({}, it, { path: promoted[curPath] })
          curPath = it.path
          changed = true
        }
        if (curPath && removedMap[curPath]) {
          changed = true
          continue
        }
        next.push(it)
      }
      if (changed) {
        root.items = next
        if (saveStateProc.queuedJson) {
          saveStateProc.queuedJson = Store.serializeState(root.items, root.shelfEdge, root.historyLimit)
        }
      }
    } catch (e) {}
  }

  function findItem(id) {
    for (var i = 0; i < items.length; i++) {
      if (items[i] && items[i].id === id) return items[i]
    }
    return null
  }

  function toggleShelf() { shelfVisible = !shelfVisible }
  function showShelf() { shelfVisible = true }
  function hideShelf() { shelfVisible = false }

  function flipShelfEdge() {
    shelfEdge = shelfEdge === "right" ? "left" : "right"
    saveState()
  }

  function applySettings(settings) {
    if (!settings) return
    if (settings.shelfEdge === "left" || settings.shelfEdge === "right") {
      shelfEdge = settings.shelfEdge
    }
    var maxH = Number(settings.maxHistory)
    if (isFinite(maxH) && maxH >= 20 && maxH <= 500) {
      historyLimit = Math.round(maxH)
    }
  }

  function openStudio() {
    if (shell && typeof shell.summon === "function") {
      shell.summon(pluginId, "{}")
    }
  }

  function toggleStudio() {
    if (shell && typeof shell.toggle === "function") {
      shell.toggle(pluginId, "{}")
    }
  }

  function upsert(item, openShelf) {
    if (!item) return
    items = Store.upsertItem(items, item, historyLimit)
    saveState()
    if (openShelf) shelfVisible = true
  }

  function stashPaths(paths, openShelf) {
    var list = Array.isArray(paths) ? paths : []
    var clean = []
    for (var i = 0; i < list.length; i++) {
      var p = Sanitize.uriToPath(list[i])
      if (p) clean.push(p)
    }
    if (clean.length === 0) return
    // Optimistically insert so UI responds immediately, then enrich size/mime via stat-files.
    for (var j = 0; j < clean.length; j++) {
      upsert(Store.makeFileItem(clean[j], { stashed: true, source: "drop" }), openShelf !== false)
    }
    statProc.enqueue(clean)
    setStatus("Stashed " + clean.length + (clean.length === 1 ? " file" : " files"))
  }

  function stashText(rawText, openShelf) {
    var item = Store.makeTextItem(rawText, { stashed: true, source: "drop" })
    if (!item) return
    upsert(item, openShelf !== false)
    setStatus("Stashed snippet")
  }

  function stashDroppedData(drop) {
    if (!drop) return false
    if (drop.hasUrls && drop.urls && drop.urls.length > 0) {
      var uris = []
      for (var i = 0; i < drop.urls.length; i++) uris.push(String(drop.urls[i]))
      var paths = Sanitize.parseUriList(uris.join("\n"))
      if (paths.length > 0) {
        stashPaths(paths, true)
        return true
      }
    }
    if (drop.hasText && drop.text) {
      var parsed = Sanitize.parseUriList(drop.text)
      if (parsed.length > 0) stashPaths(parsed, true)
      else stashText(drop.text, true)
      return true
    }
    return false
  }

  function stashItemById(id) {
    items = Store.setFlag(items, id, "stashed", true)
    saveState()
    shelfVisible = true
    setStatus("Added to shelf")
  }

  function unstashItemById(id) {
    items = Store.setFlag(items, id, "stashed", false)
    saveState()
    setStatus("Removed from shelf")
  }

  function togglePin(id) {
    items = Store.toggleFlag(items, id, "pinned")
    saveState()
  }

  function removeItem(id) {
    items = Store.removeById(items, id)
    saveState()
  }

  function clearShelf() {
    items = Store.clearShelf(items)
    saveState()
    setStatus("Shelf cleared")
  }

  function clearUnpinnedHistory() {
    items = Store.clearUnpinnedHistory(items)
    saveState()
    setStatus("Cleared unpinned history")
  }

  function ingestClipboardJson(line, asStashed) {
    var raw = String(line || "").trim()
    if (!raw) return
    try {
      var msg = JSON.parse(raw)
      if (msg.type === "image" && msg.path) {
        upsert(Store.makeImageItem(msg.path, msg.mime, {
          size: msg.size,
          stashed: !!asStashed,
          source: "clipboard"
        }), !!asStashed)
      } else if (msg.type === "files" && Array.isArray(msg.paths)) {
        for (var i = 0; i < msg.paths.length; i++) {
          upsert(Store.makeFileItem(msg.paths[i], {
            stashed: !!asStashed,
            source: "clipboard"
          }), !!asStashed)
        }
        statProc.enqueue(msg.paths)
      } else if (msg.type === "text" && msg.text) {
        upsert(Store.makeTextItem(msg.text, {
          stashed: !!asStashed,
          source: "clipboard"
        }), !!asStashed)
      }
    } catch (e) {}
  }

  function stashClipboardNow() {
    snapshotStashProc.running = true
  }

  function copyItem(item) {
    if (!item) return
    if (item.path) {
      if (item.kind === "image") {
        Util.execArgv([transformScript, "copy-file", item.mime || "image/png", item.path])
      } else {
        copyStdinProc.send("copy-uris", Sanitize.fileUri(item.path) + "\n")
      }
      setStatus("Copied " + item.title)
    } else if (item.text) {
      copyStdinProc.send("copy-text", item.text)
      setStatus("Copied text (" + item.text.length + " chars)")
    }
  }

  function copyColor(hex) {
    if (!hex) return
    copyStdinProc.send("copy-text", hex)
    setStatus("Copied " + hex)
  }

  function copyAllShelfUris() {
    var uris = []
    var texts = []
    for (var i = 0; i < shelfItems.length; i++) {
      var it = shelfItems[i]
      if (it.path) uris.push(Sanitize.fileUri(it.path))
      else if (it.text) texts.push(it.text)
    }
    if (uris.length > 0) {
      copyStdinProc.send("copy-uris", uris.join("\n") + "\n")
      setStatus("Copied " + uris.length + " file URIs")
    } else if (texts.length > 0) {
      copyStdinProc.send("copy-text", texts.join("\n\n"))
      setStatus("Copied " + texts.length + " snippets")
    }
  }

  function openFileItem(item) {
    if (!item || !item.path) return
    Util.execArgv(["xdg-open", item.path])
  }

  function runRedact(id) {
    var item = findItem(id)
    if (!item || !item.text) return
    var res = Transforms.redactSecrets(item.text)
    if (res.count === 0) {
      setStatus("No secrets or PII detected")
      return
    }
    var clean = Store.makeTextItem(res.text, { stashed: true, source: "transform" })
    upsert(clean, false)
    copyStdinProc.send("copy-text", res.text)
    setStatus("Redacted " + res.count + " item(s) (" + res.types.join(", ") + ") & copied")
  }

  function runPrettyJson(id) {
    var item = findItem(id)
    if (!item || !item.text) return
    var res = Transforms.formatJson(item.text)
    if (!res.ok) {
      setStatus("Not valid JSON")
      return
    }
    var formatted = Store.makeTextItem(res.text, { stashed: item.stashed, source: "transform" })
    upsert(formatted, false)
    copyStdinProc.send("copy-text", res.text)
    setStatus("Formatted JSON & copied")
  }

  function runOcr(id) {
    var item = findItem(id)
    if (!item || !item.path || busyAction !== "") return
    busyAction = "Running OCR…"
    ocrProc.command = [transformScript, "ocr", item.path]
    ocrProc.running = true
  }

  function runOptimize(id) {
    var item = findItem(id)
    if (!item || !item.path || busyAction !== "") return
    busyAction = "Stripping EXIF & optimizing…"
    optimizeProc.command = [transformScript, "optimize", item.path]
    optimizeProc.running = true
  }

  function runQrEncode(id) {
    var item = findItem(id)
    if (!item || !item.text || busyAction !== "") return
    busyAction = "Generating QR…"
    qrEncodeProc.payload = item.text
    qrEncodeProc.running = true
  }

  function runQrDecode(id) {
    var item = findItem(id)
    if (!item || !item.path || busyAction !== "") return
    busyAction = "Decoding QR…"
    qrDecodeProc.command = [transformScript, "qr-decode", item.path]
    qrDecodeProc.running = true
  }

  Component.onCompleted: {
    capsProc.running = true
    gcProc.running = true
  }

  Timer {
    id: statusClearTimer
    interval: 4000
    onTriggered: root.statusMessage = ""
  }

  Process {
    id: saveStateProc
    property string queuedJson: ""
    property string activeB64: ""
    stdinEnabled: true
    command: [root.transformScript, "save-and-gc", "--b64"]
    function enqueue(rawJson) {
      queuedJson = rawJson
      if (!running && !gcProc.running) flushNext()
    }
    function flushNext() {
      if (!queuedJson || running || gcProc.running) return
      activeB64 = root.utf8ToBase64(queuedJson)
      queuedJson = ""
      running = true
    }
    onStarted: {
      write(activeB64 + "\n")
      activeB64 = ""
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.applyGcResult(text, !saveStateProc.queuedJson)
      }
    }
    onExited: {
      if (queuedJson) flushNext()
    }
  }

  Process {
    id: gcProc
    command: [root.transformScript, "load-and-gc"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var res = JSON.parse(text || "{}")
          if (res.state !== undefined) {
            root.loadState(JSON.stringify(res.state))
          }
          root.applyGcResult(text, !saveStateProc.queuedJson)
        } catch (e) {}
      }
    }
    onExited: function(code) {
      if (!root.startupGcDone) {
        root.startupGcDone = true
        if (code === 0) root.startWatchers()
        else root.setStatus("Failed to load OmaStash state")
      }
      if (saveStateProc.queuedJson) saveStateProc.flushNext()
    }
  }

  Process {
    id: capsProc
    command: [root.transformScript, "caps"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try { root.caps = JSON.parse(text) } catch (e) {}
      }
    }
  }

  Process {
    id: initialSnapshotProc
    command: [root.watchScript, "snapshot"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.ingestClipboardJson(text, false)
    }
  }

  Process {
    id: snapshotStashProc
    command: [root.watchScript, "snapshot"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (String(text || "").trim()) {
          root.ingestClipboardJson(text, true)
          root.setStatus("Stashed current clipboard")
        } else {
          root.setStatus("Clipboard is empty or sensitive")
        }
      }
    }
  }

  Process {
    id: watchProc
    command: [root.watchScript, "watch"]
    stdout: SplitParser {
      onRead: function(line) { root.ingestClipboardJson(line, false) }
    }
    onExited: watchRestartTimer.restart()
  }

  Timer {
    id: watchRestartTimer
    interval: 1500
    onTriggered: if (!watchProc.running) watchProc.running = true
  }

  Process {
    id: copyStdinProc
    property string pendingB64: ""
    stdinEnabled: true
    function send(subcmd, rawText) {
      pendingB64 = root.utf8ToBase64(rawText)
      command = [root.transformScript, subcmd, "--b64"]
      if (running) running = false
      running = true
    }
    onStarted: {
      write(pendingB64 + "\n")
      pendingB64 = ""
    }
  }

  Process {
    id: statProc
    property string pendingB64: ""
    stdinEnabled: true
    function enqueue(paths) {
      if (!paths || paths.length === 0) return
      pendingB64 = root.utf8ToBase64(paths.join("\n") + "\n")
      command = [root.transformScript, "stat-files", "--b64"]
      if (!running) running = true
    }
    onStarted: {
      write(pendingB64 + "\n")
      pendingB64 = ""
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var stats = JSON.parse(text || "[]")
          var next = root.items.slice()
          var changed = false
          for (var i = 0; i < stats.length; i++) {
            var s = stats[i]
            for (var j = 0; j < next.length; j++) {
              if (next[j] && next[j].path === s.path) {
                next[j] = Store.makeFileItem(s.path, {
                  id: next[j].id,
                  mime: s.mime,
                  size: s.size,
                  isDir: s.isDir,
                  pinned: next[j].pinned,
                  stashed: next[j].stashed,
                  createdAt: next[j].createdAt,
                  nowMs: next[j].updatedAt,
                  source: next[j].source
                })
                changed = true
              }
            }
          }
          if (changed) {
            root.items = next
            root.saveState()
          }
        } catch (e) {}
      }
    }
  }

  Process {
    id: ocrProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.busyAction = ""
        var out = Sanitize.plainText(text, 0).trim()
        if (!out) {
          root.setStatus("OCR found no text")
          return
        }
        var ocrItem = Store.makeTextItem(out, { stashed: true, source: "transform" })
        root.upsert(ocrItem, false)
        copyStdinProc.send("copy-text", out)
        root.setStatus("OCR copied (" + out.length + " chars) & stashed")
      }
    }
    onExited: function(code) {
      if (code !== 0 && root.busyAction !== "") {
        root.busyAction = ""
        root.setStatus("OCR failed")
      }
    }
  }

  Process {
    id: optimizeProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.busyAction = ""
        try {
          var res = JSON.parse(text)
          if (res && res.path) {
            root.upsert(Store.makeImageItem(res.path, res.mime, {
              size: res.afterBytes,
              stashed: true,
              source: "transform"
            }), false)
            root.setStatus("EXIF stripped · " + Sanitize.formatBytes(res.beforeBytes) + " → " + Sanitize.formatBytes(res.afterBytes))
          }
        } catch (e) {
          root.setStatus("Image optimization failed")
        }
      }
    }
  }

  Process {
    id: qrEncodeProc
    property string payload: ""
    stdinEnabled: true
    command: [root.transformScript, "qr-encode", "--b64"]
    onStarted: {
      write(root.utf8ToBase64(payload) + "\n")
      payload = ""
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.busyAction = ""
        try {
          var res = JSON.parse(text)
          if (res && res.path) {
            root.upsert(Store.makeImageItem(res.path, res.mime, {
              size: res.size,
              stashed: true,
              source: "transform"
            }), false)
            root.setStatus("QR code created & stashed")
          }
        } catch (e) {
          root.setStatus("QR encode failed")
        }
      }
    }
  }

  Process {
    id: qrDecodeProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.busyAction = ""
        var out = Sanitize.plainText(text, 0).trim()
        if (!out) {
          root.setStatus("No QR code found")
          return
        }
        root.upsert(Store.makeTextItem(out, { stashed: true, source: "transform" }), false)
        copyStdinProc.send("copy-text", out)
        root.setStatus("Decoded QR & copied")
      }
    }
    onExited: function(code) {
      if (code !== 0 && root.busyAction !== "") {
        root.busyAction = ""
        root.setStatus("No QR code found")
      }
    }
  }

  ShellIpc {
    target: "omastash"
    function toggleShelf(): string {
      root.toggleShelf()
      return root.shelfVisible ? "shown" : "hidden"
    }
    function openStudio(): string {
      root.openStudio()
      return "ok"
    }
    function stashClipboard(): string {
      root.stashClipboardNow()
      return "ok"
    }
    function clearShelf(): string {
      root.clearShelf()
      return "ok"
    }
    function status(): string {
      return JSON.stringify({
        shelfVisible: root.shelfVisible,
        shelfCount: root.shelfCount,
        totalCount: root.totalCount,
        shelfEdge: root.shelfEdge
      })
    }
  }

  ShelfWindow {
    service: root
  }
}

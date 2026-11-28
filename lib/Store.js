.pragma library
.import "Sanitize.js" as Sanitize
.import "Transforms.js" as Transforms

function nextId(prefix, nowMs) {
  var ts = Number(nowMs || Date.now())
  var rand = Math.floor(Math.random() * 1000000).toString(36)
  return (prefix || "item") + "-" + ts.toString(36) + "-" + rand
}

function makeFileItem(path, meta) {
  var p = String(path || "").trim()
  if (!p) return null
  var m = meta || {}
  var now = Number(m.nowMs || Date.now())
  var mime = String(m.mime || "")
  var isImg = mime.indexOf("image/") === 0 || Sanitize.isImagePath(p)
  var kind = isImg ? "image" : "file"
  var size = Number(m.size || 0)
  var name = Sanitize.oneLine(Sanitize.basename(p), 120) || p
  var ext = Sanitize.extension(p)
  var subParts = []
  if (m.isDir) subParts.push("folder")
  else if (ext) subParts.push(ext.toUpperCase())
  if (size > 0) subParts.push(Sanitize.formatBytes(size))

  return {
    id: String(m.id || nextId(kind, now)),
    kind: kind,
    title: name,
    subtitle: subParts.join(" · ") || (isImg ? "Image" : "File"),
    text: "",
    path: p,
    mime: mime || (isImg ? "image/png" : "application/octet-stream"),
    size: isFinite(size) ? size : 0,
    isDir: !!m.isDir,
    colors: [],
    pinned: !!m.pinned,
    stashed: m.stashed !== undefined ? !!m.stashed : true,
    createdAt: Number(m.createdAt || now),
    updatedAt: now,
    source: String(m.source || "drop")
  }
}

function makeImageItem(path, mime, meta) {
  var m = meta || {}
  m.mime = mime || "image/png"
  var item = makeFileItem(path, m)
  if (!item) return null
  item.kind = "image"
  return item
}

function makeTextItem(rawText, meta) {
  var text = Sanitize.plainText(rawText, 0)
  if (!text.trim()) return null
  var m = meta || {}
  var now = Number(m.nowMs || Date.now())
  var textKind = Transforms.classifyText(text)
  var kind = textKind === "url" ? "url" : (textKind === "color" ? "color" : "text")
  var colors = Transforms.extractColors(text)
  var lineCount = text.split(/\r?\n/).length
  var title = Sanitize.oneLine(text, 120)
  var subtitle = kind === "url"
    ? "URL · " + text.trim().length + " chars"
    : (kind === "color"
      ? "Color swatch"
      : (textKind === "json" ? "JSON · " : "") + text.length + " chars" + (lineCount > 1 ? " · " + lineCount + " lines" : ""))

  return {
    id: String(m.id || nextId(kind, now)),
    kind: kind,
    title: title,
    subtitle: subtitle,
    text: text,
    path: "",
    mime: "text/plain",
    size: text.length,
    isDir: false,
    colors: colors,
    pinned: !!m.pinned,
    stashed: !!m.stashed,
    createdAt: Number(m.createdAt || now),
    updatedAt: now,
    source: String(m.source || "clipboard")
  }
}

function dedupeKey(item) {
  if (!item) return ""
  if (item.path) return "path:" + item.path
  return "text:" + item.text
}

function normalizeItem(raw) {
  if (!raw || typeof raw !== "object") return null
  if (raw.path) {
    return makeFileItem(raw.path, {
      id: raw.id,
      mime: raw.mime,
      size: raw.size,
      isDir: raw.isDir,
      pinned: raw.pinned,
      stashed: raw.stashed,
      createdAt: raw.createdAt,
      nowMs: raw.updatedAt || raw.createdAt,
      source: raw.source
    })
  }
  if (raw.text) {
    return makeTextItem(raw.text, {
      id: raw.id,
      pinned: raw.pinned,
      stashed: raw.stashed,
      createdAt: raw.createdAt,
      nowMs: raw.updatedAt || raw.createdAt,
      source: raw.source
    })
  }
  return null
}

function upsertItem(list, incoming, limit) {
  var item = normalizeItem(incoming)
  var current = Array.isArray(list) ? list : []
  var max = Math.max(10, Number(limit || 200))
  if (!item) return current.slice()

  var key = dedupeKey(item)
  var preservedPinned = item.pinned
  var preservedStashed = item.stashed
  var preservedId = item.id
  var preservedCreated = item.createdAt
  var rest = []

  for (var i = 0; i < current.length; i++) {
    var existing = current[i]
    if (!existing) continue
    if (dedupeKey(existing) === key) {
      preservedPinned = preservedPinned || !!existing.pinned
      preservedStashed = preservedStashed || !!existing.stashed
      preservedId = existing.id
      preservedCreated = existing.createdAt
    } else {
      rest.push(existing)
    }
  }

  item.id = preservedId
  item.pinned = preservedPinned
  item.stashed = preservedStashed
  item.createdAt = preservedCreated

  var merged = [item].concat(rest)
  return trimToLimit(merged, max)
}

function trimToLimit(list, max) {
  if (list.length <= max) return list
  var kept = []
  var unpinnedCount = 0
  var pinnedTotal = 0
  for (var i = 0; i < list.length; i++) {
    if (list[i].pinned || list[i].stashed) pinnedTotal += 1
  }
  var unpinnedBudget = Math.max(0, max - pinnedTotal)
  for (var j = 0; j < list.length; j++) {
    var it = list[j]
    if (it.pinned || it.stashed) {
      kept.push(it)
    } else if (unpinnedCount < unpinnedBudget) {
      kept.push(it)
      unpinnedCount += 1
    }
  }
  return kept
}

function toggleFlag(list, id, field) {
  var current = Array.isArray(list) ? list : []
  var out = []
  for (var i = 0; i < current.length; i++) {
    var it = current[i]
    if (it && it.id === id) {
      var copy = Object.assign({}, it)
      copy[field] = !copy[field]
      out.push(copy)
    } else {
      out.push(it)
    }
  }
  return out
}

function setFlag(list, id, field, value) {
  var current = Array.isArray(list) ? list : []
  var out = []
  for (var i = 0; i < current.length; i++) {
    var it = current[i]
    if (it && it.id === id) {
      var copy = Object.assign({}, it)
      copy[field] = !!value
      out.push(copy)
    } else {
      out.push(it)
    }
  }
  return out
}

function removeById(list, id) {
  var current = Array.isArray(list) ? list : []
  return current.filter(function(it) { return it && it.id !== id })
}

function clearShelf(list) {
  var current = Array.isArray(list) ? list : []
  var out = []
  for (var i = 0; i < current.length; i++) {
    var it = current[i]
    if (!it) continue
    if (it.source === "drop" && !it.pinned) continue
    if (it.stashed) {
      var copy = Object.assign({}, it)
      copy.stashed = false
      out.push(copy)
    } else {
      out.push(it)
    }
  }
  return out
}

function clearUnpinnedHistory(list) {
  var current = Array.isArray(list) ? list : []
  return current.filter(function(it) { return it && (it.pinned || it.stashed) })
}

function matchesTab(item, tab) {
  if (!item) return false
  if (tab === "shelf") return !!item.stashed
  if (tab === "pinned") return !!item.pinned
  if (tab === "images") return item.kind === "image"
  if (tab === "files") return item.kind === "file" || item.kind === "image"
  if (tab === "text") return item.kind === "text" || item.kind === "url" || item.kind === "color"
  return true
}

function matchesQuery(item, query) {
  var q = String(query || "").trim().toLowerCase()
  if (!q) return true
  var tokens = q.split(/\s+/)
  var hay = (
    String(item.title || "") + " " +
    String(item.text || "") + " " +
    String(item.path || "") + " " +
    String(item.mime || "") + " " +
    String(item.kind || "")
  ).toLowerCase()
  for (var i = 0; i < tokens.length; i++) {
    if (hay.indexOf(tokens[i]) === -1) return false
  }
  return true
}

function filterItems(list, tab, query) {
  var current = Array.isArray(list) ? list : []
  var pinnedFirst = []
  var rest = []
  for (var i = 0; i < current.length; i++) {
    var it = current[i]
    if (!matchesTab(it, tab) || !matchesQuery(it, query)) continue
    if (tab !== "shelf" && it.pinned) pinnedFirst.push(it)
    else rest.push(it)
  }
  return pinnedFirst.concat(rest)
}

function counts(list) {
  var current = Array.isArray(list) ? list : []
  var c = { shelf: 0, all: 0, images: 0, files: 0, text: 0, pinned: 0 }
  for (var i = 0; i < current.length; i++) {
    var it = current[i]
    if (!it) continue
    c.all += 1
    if (it.stashed) c.shelf += 1
    if (it.pinned) c.pinned += 1
    if (it.kind === "image") c.images += 1
    if (it.kind === "file" || it.kind === "image") c.files += 1
    if (it.kind === "text" || it.kind === "url" || it.kind === "color") c.text += 1
  }
  return c
}

function parseState(raw) {
  try {
    var data = JSON.parse(String(raw || "{}"))
    var rawItems = Array.isArray(data) ? data : (Array.isArray(data.items) ? data.items : [])
    var items = []
    for (var i = 0; i < rawItems.length; i++) {
      var norm = normalizeItem(rawItems[i])
      if (norm) items.push(norm)
    }
    return {
      items: items,
      shelfEdge: data && data.shelfEdge === "left" ? "left" : "right"
    }
  } catch (e) {
    return { items: [], shelfEdge: "right" }
  }
}

function serializeState(items, shelfEdge, limit) {
  var trimmed = trimToLimit(Array.isArray(items) ? items : [], Math.max(10, Number(limit || 200)))
  return JSON.stringify({
    version: 1,
    shelfEdge: shelfEdge === "left" ? "left" : "right",
    items: trimmed
  }, null, 2) + "\n"
}

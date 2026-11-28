.pragma library

function plainText(value, maxLen) {
  var raw = String(value === undefined || value === null ? "" : value)
  // Strip Unicode bidi overrides/isolates and non-printable control chars.
  var clean = raw
    .replace(/[\u200E\u200F\u202A-\u202E\u2066-\u2069]/g, "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "")
  if (maxLen && maxLen > 0 && clean.length > maxLen) {
    return clean.slice(0, maxLen - 1) + "…"
  }
  return clean
}

function oneLine(value, maxLen) {
  var clean = plainText(value, 0).replace(/[\r\n\t\s]+/g, " ").trim()
  if (maxLen && maxLen > 0 && clean.length > maxLen) {
    return clean.slice(0, maxLen - 1) + "…"
  }
  return clean
}

function fileUri(path) {
  var p = String(path || "")
  if (!p) return ""
  if (p.indexOf("file://") === 0) return p
  return "file://" + p.split("/").map(encodeURIComponent).join("/")
}

function uriToPath(uri) {
  var s = String(uri || "").trim()
  if (!s) return ""
  if (s.charAt(0) === "/") return s
  if (s.indexOf("file://") !== 0) return ""
  var rest = s.slice(7)
  if (rest.indexOf("localhost/") === 0) rest = rest.slice(9)
  if (rest.charAt(0) !== "/") return ""
  try {
    return decodeURIComponent(rest)
  } catch (e) {
    return rest
  }
}

function parseUriList(raw) {
  var lines = String(raw || "").split(/\r?\n/)
  var seen = {}
  var out = []
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (!line || line.charAt(0) === "#") continue
    var path = uriToPath(line)
    if (path && !seen[path]) {
      seen[path] = true
      out.push(path)
    }
  }
  return out
}

function basename(path) {
  var p = String(path || "").replace(/\/+$/, "")
  var idx = p.lastIndexOf("/")
  return idx >= 0 ? p.slice(idx + 1) : p
}

function extension(path) {
  var name = basename(path)
  var idx = name.lastIndexOf(".")
  return idx > 0 ? name.slice(idx + 1).toLowerCase() : ""
}

function isImagePath(path) {
  return /^(png|jpe?g|webp|gif|bmp|tiff?|avif|svg)$/i.test(extension(path))
}

function formatBytes(bytes) {
  var n = Number(bytes)
  if (!isFinite(n) || n <= 0) return ""
  if (n < 1024) return Math.round(n) + " B"
  if (n < 1024 * 1024) return (n / 1024).toFixed(n < 10 * 1024 ? 1 : 0) + " KB"
  if (n < 1024 * 1024 * 1024) return (n / (1024 * 1024)).toFixed(1) + " MB"
  return (n / (1024 * 1024 * 1024)).toFixed(2) + " GB"
}

function relativeAge(tsMs, nowMs) {
  var ts = Number(tsMs)
  var now = Number(nowMs || Date.now())
  if (!isFinite(ts) || ts <= 0) return ""
  var diff = Math.max(0, Math.floor((now - ts) / 1000))
  if (diff < 15) return "now"
  if (diff < 60) return diff + "s"
  if (diff < 3600) return Math.floor(diff / 60) + "m"
  if (diff < 86400) return Math.floor(diff / 3600) + "h"
  return Math.floor(diff / 86400) + "d"
}

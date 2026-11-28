.pragma library

function redactSecrets(rawText) {
  var text = String(rawText || "")
  var count = 0
  var typeSet = {}

  function applyRule(regex, label, replacer) {
    text = text.replace(regex, function() {
      count += 1
      typeSet[label] = true
      return typeof replacer === "function"
        ? replacer.apply(null, arguments)
        : replacer
    })
  }

  applyRule(/\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/g, "AWS key", "[REDACTED_AWS_KEY]")
  applyRule(/\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b/g, "GitHub token", "[REDACTED_TOKEN]")
  applyRule(/\bgithub_pat_[A-Za-z0-9_]{20,}\b/g, "GitHub PAT", "[REDACTED_TOKEN]")
  applyRule(/\bsk-(?:ant-|proj-|live-|test-)?[A-Za-z0-9_-]{20,}\b/g, "API key", "[REDACTED_API_KEY]")
  applyRule(/\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b/g, "JWT", "[REDACTED_JWT]")
  applyRule(/\b(Bearer|Basic)\s+[A-Za-z0-9._~+\/=-]{12,}/g, "Auth header", function(_, scheme) {
    return scheme + " [REDACTED_TOKEN]"
  })
  applyRule(/\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/g, "Email", "[REDACTED_EMAIL]")
  applyRule(
    /\b(?:10\.(?:\d{1,3}\.){2}\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b/g,
    "Private IP",
    "[REDACTED_PRIVATE_IP]"
  )

  return {
    text: text,
    count: count,
    types: Object.keys(typeSet)
  }
}

function extractColors(rawText) {
  var text = String(rawText || "")
  var regex = /#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3})\b|rgba?\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}(?:\s*,\s*(?:0|1|0?\.\d+))?\s*\)|hsla?\(\s*\d{1,3}\s*,\s*\d{1,3}%\s*,\s*\d{1,3}%(?:\s*,\s*(?:0|1|0?\.\d+))?\s*\)/g
  var seen = {}
  var colors = []
  var match
  while ((match = regex.exec(text)) !== null) {
    var token = match[0]
    var key = token.toLowerCase()
    if (!seen[key]) {
      seen[key] = true
      colors.push(token.charAt(0) === "#" ? token.toUpperCase() : token)
      if (colors.length >= 8) break
    }
  }
  return colors
}

function formatJson(rawText) {
  var trimmed = String(rawText || "").trim()
  if (!trimmed || (trimmed.charAt(0) !== "{" && trimmed.charAt(0) !== "[")) {
    return { ok: false, text: String(rawText || "") }
  }
  try {
    var parsed = JSON.parse(trimmed)
    return { ok: true, text: JSON.stringify(parsed, null, 2) }
  } catch (e) {
    return { ok: false, text: String(rawText || "") }
  }
}

function isUrl(rawText) {
  var trimmed = String(rawText || "").trim()
  return /^https?:\/\/[^\s]+$/i.test(trimmed)
}

function classifyText(rawText) {
  var trimmed = String(rawText || "").trim()
  if (!trimmed) return "text"
  if (isUrl(trimmed)) return "url"
  var colors = extractColors(trimmed)
  if (colors.length === 1 && trimmed.toLowerCase() === colors[0].toLowerCase()) return "color"
  if (formatJson(trimmed).ok) return "json"
  return "text"
}

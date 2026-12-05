// Which tray item belongs to which special-cased app. Matched by the item's
// status-notifier Id first, then its Title, never by its tooltip: tooltips
// are live text the app controls (a track title, a sync status), so
// "Warpaint – Love Is To Die" must not be mistaken for Cloudflare WARP.
//
// A name matches an Id or Title that equals it or starts with it followed by
// a separator ("remmina-icon", "warp-taskbar", "Cloudflare WARP"), so
// "Warpinator" or "Steamboat" stay ordinary items. Titles are the fallback
// because some toolkits export random or generic Ids: WARP (Flutter
// tray_manager) registers a random Id with the Title "warp-taskbar", and
// Chromium apps use "chrome_status_icon_1" with the app name as Title.
var APPS = {
  onepassword: ["1password"],
  spotify: ["spotify"],
  steam: ["steam"],
  remmina: ["remmina", "org.remmina.remmina"],
  chatgpt: ["chatgpt", "openai"],
  warp: ["warp-taskbar", "cloudflare-warp", "cloudflare"]
}

function text(value) {
  return String(value === undefined || value === null ? "" : value).trim().toLowerCase()
}

function canScanLabel(value) {
  return typeof value === "string" && value.length <= MENU_LABEL_SCAN_MAX
}

function nameMatches(value, name) {
  if (!canScanLabel(value)) return false
  var subject = text(value)
  if (subject === "" || subject.indexOf(name) !== 0) return false
  if (subject.length === name.length) return true
  return /[\s\-_.:]/.test(subject.charAt(name.length))
}

function appKind(item) {
  if (!item) return ""
  var fields = [item.id, item.title]
  for (var f = 0; f < fields.length; f++) {
    for (var kind in APPS) {
      var names = APPS[kind]
      for (var n = 0; n < names.length; n++) {
        if (nameMatches(fields[f], names[n])) return kind
      }
    }
  }
  return ""
}

// Apps that hide their window to the tray and whose Activate does nothing
// (libayatana-appindicator items such as Spotify). Left-click brings the
// window back: focus it when it is mapped, otherwise trigger the app's own
// menu entry that shows it. Matched like APPS, by Id then Title.
var SPOTIFY_WINDOW = { windowClass: "spotify", showEntry: "show spotify" }

function windowApp(item) {
  return appKind(item) === "spotify" ? SPOTIFY_WINDOW : null
}

// The app's window among `windows` ({ wmClass, address, focusOrder }): the
// most recently focused one with the app's class, or null. The result's
// address always has its 0x prefix (Quickshell reports it without one).
function appWindow(app, windows) {
  if (!app) return null
  var found = null
  for (var i = 0; i < (windows || []).length; i++) {
    var win = windows[i] || {}
    if (text(win.wmClass) !== app.windowClass) continue
    var address = String(win.address || "").replace(/^0x/i, "")
    if (!/^[0-9a-f]+$/i.test(address)) continue
    if (!found || Number(win.focusOrder) < Number(found.focusOrder))
      found = { wmClass: win.wmClass, address: "0x" + address, focusOrder: win.focusOrder }
  }
  return found
}

// Index of the menu entry that shows the app's window, or -1.
function showWindowEntry(app, entries) {
  if (!app) return -1
  for (var i = 0; i < (entries || []).length; i++) {
    var entry = entries[i] || {}
    if (!entry.isSeparator && entry.enabled !== false && canScanLabel(entry.text) && text(entry.text) === app.showEntry) return i
  }
  return -1
}

// A glyph from the widget's `glyphs` setting in shell.json: an object from
// app name to glyph, matched like APPS (Id, then Title), e.g.
// { "spotify": "\u{f1bc}" }. Empty when nothing matches.
function customGlyph(item, glyphs) {
  if (!item || !glyphs || typeof glyphs !== "object" || Array.isArray(glyphs)) return ""
  var fields = [item.id, item.title]
  for (var f = 0; f < fields.length; f++) {
    for (var name in glyphs) {
      var glyph = glyphs[name]
      if (typeof glyph !== "string" || glyph.trim() === "") continue
      if (nameMatches(fields[f], text(name))) return glyph.trim()
    }
  }
  return ""
}

// Theme-aware Nerd Font glyphs for low-contrast tray bitmaps; the user's
// `glyphs` setting wins over the built-in ones.
function replacementGlyph(item, glyphs) {
  var custom = customGlyph(item, glyphs)
  if (custom !== "") return custom
  var kind = appKind(item)
  if (kind === "steam") return "\u{f1b6}"
  if (kind === "remmina") return "\u{eb3a}"
  if (kind === "chatgpt") return "\u{ec81}"
  return ""
}

// Choose a mark only when the tray has no safe image to draw.
function fallbackGlyph(item) {
  var kind = appKind(item)
  if (kind === "warp") return "\u{e792}"
  return String(item && item.icon || "").startsWith("image://qspixmap/") ? "\u{f2d0}" : ""
}

// WARP advertises Activate, but its useful tray surface is the menu. Apps
// with menu shortcuts open their menu too. 1Password keeps normal activation.
function primaryClickOpensMenu(item) {
  var kind = appKind(item)
  return !!item && (item.onlyMenu === true || (kind !== "" && kind !== "onepassword" && kind !== "spotify"))
}

// The WARP client reports its state as an absolute PNG name. Treat only
// the basename as a state token; the file never becomes an image source.
function warpState(item) {
  var url = String(item && item.icon || "")
  if (url.length > ICON_URL_MAX || url.indexOf("image://icon//") !== 0 || appKind(item) !== "warp")
    return ""
  var path = url.split("?")[0]
  var name = path.slice(path.lastIndexOf("/") + 1)
  switch (name) {
  case "connected.png": return "connected"
  case "disconnected.png": return "disconnected"
  case "attention.png": return "attention"
  case "attention_disconnected.png": return "attention_disconnected"
  default: return ""
  }
}

// WARP's package owns these two PNGs. The tray item selects a state, never a
// filename. Attention uses the same connection artwork with a separate dot.
function warpArtwork(state) {
  var dir = "file:///usr/lib/warp/data/flutter_assets/assets/tray_icons/pngs/"
  if (state === "connected" || state === "attention") return dir + "connected.png"
  if (state === "disconnected" || state === "attention_disconnected") return dir + "disconnected.png"
  return ""
}

// The bar tooltip text for a tray item: its tooltip title, else its Title
// or Id. All three come from the app, unbounded; Tray.qml caps the text with
// FoamyText.tooltip() before the host sizes its popup to it.
function tooltipText(item) {
  if (!item) return ""
  return String(item.tooltipTitle || item.title || item.id || "")
}

// qsimage holds DBusMenu icon-data in memory. Tray qspixmap is a deferred
// compositor in Quickshell 0.3.2 and may resolve client-supplied filenames.
// Only pass image handles of the expected shape and installed theme names.
var THEME_ICON_NAME = /^[A-Za-z0-9][A-Za-z0-9._+@-]{0,254}$/
var MEMORY_IMAGE = /^image:\/\/qsimage\/[0-9]+\/[0-9]+$/
var ICON_URL_MAX = 8192

function themedIcon(name, hasThemeIcon) {
  return typeof name === "string" && name.length <= 255 && THEME_ICON_NAME.test(name) && hasThemeIcon(name)
    ? "image://icon/" + name : ""
}

function iconSource(source, hasThemeIcon, appId) {
  var url = String(source === undefined || source === null ? "" : source)
  if (url.length > ICON_URL_MAX)
    return ""
  if (MEMORY_IMAGE.test(url))
    return url
  if (url.indexOf("image://qspixmap/") === 0)
    return themedIcon(appId, hasThemeIcon)
  if (url.indexOf("image://icon/") !== 0)
    return ""
  return themedIcon(url.slice("image://icon/".length).split("?")[0], hasThemeIcon)
}

// Symbolic icons ship a fixed fill (often near-white) that the host is meant
// to recolor to its foreground; detect them by the freedesktop "-symbolic"
// name suffix so they can be tinted instead of rendered as-is.
function iconIsSymbolic(icon) {
  var url = String(icon === undefined || icon === null ? "" : icon)
  if (url.length > ICON_URL_MAX)
    return false
  return url.split("?")[0].slice(-9) === "-symbolic"
}

// A menu entry's label on one line, stripped of C0/C1 control characters and
// capped at MENU_LABEL_MAX code points (ending in "…" when cut) before
// QQuickText shapes it. Line breaks and the whitespace around them fold into
// one space; tabs and form feeds become spaces. Scanning stops at
// MENU_LABEL_SCAN_MAX code units so a megabyte label cannot stall the UI thread.
var MENU_LABEL_MAX = 200
var MENU_LABEL_SCAN_MAX = 8192

function isMenuBreak(code) {
  return code === 10 || code === 13 || code === 0x2028 || code === 0x2029
}

function isMenuControl(code) {
  return (code <= 0x1f && code !== 9 && code !== 10 && code !== 11 && code !== 12 && code !== 13)
    || (code >= 0x7f && code <= 0x9f)
}

function isMenuContinuation(token) {
  var code = token.charCodeAt(0)
  return token.length === 1 && ((code >= 0x0300 && code <= 0x036f) || code === 0x200d || (code >= 0xfe00 && code <= 0xfe0f))
}

function cutMenuChars(chars) {
  var cut = MENU_LABEL_MAX - 1
  while (cut > 0 && isMenuContinuation(chars[cut]))
    cut--
  return chars.slice(0, cut).join("") + "\u2026"
}

function menuLabel(value) {
  var source = value === undefined || value === null ? "" : String(value)
  var chars = []
  var ws = []
  var hadBreak = false
  var limit = Math.min(source.length, MENU_LABEL_SCAN_MAX)
  var i = 0
  while (i < limit) {
    var code = source.charCodeAt(i)
    if (isMenuControl(code)) {
      i++
      continue
    }
    if (isMenuBreak(code)) {
      hadBreak = true
      if (chars.length >= MENU_LABEL_MAX)
        return cutMenuChars(chars)
      i++
      continue
    }
    if (code === 32 || code === 9 || code === 11 || code === 12 || (code >= 0xa0 && /\s/.test(source.charAt(i)))) {
      if (!hadBreak && chars.length + ws.length <= MENU_LABEL_MAX)
        ws.push(code <= 32 ? " " : source.charAt(i))
      i++
      continue
    }
    var flush = hadBreak ? [" "] : ws
    ws = []
    hadBreak = false
    for (var w = 0; w < flush.length; w++) {
      if (chars.length === MENU_LABEL_MAX)
        return cutMenuChars(chars)
      chars.push(flush[w])
    }
    var width = code >= 0xd800 && code <= 0xdbff && i + 1 < source.length
      && source.charCodeAt(i + 1) >= 0xdc00 && source.charCodeAt(i + 1) <= 0xdfff ? 2 : 1
    if (chars.length === MENU_LABEL_MAX)
      return cutMenuChars(chars)
    chars.push(source.slice(i, i + width))
    i += width
  }
  var tail = hadBreak ? [" "] : ws
  for (var t = 0; t < tail.length; t++) {
    if (chars.length === MENU_LABEL_MAX)
      return cutMenuChars(chars)
    chars.push(tail[t])
  }
  if (i < source.length)
    return chars.length >= MENU_LABEL_MAX ? cutMenuChars(chars) : chars.join("") + "\u2026"
  return chars.join("")
}

// Menu rows the tray hides: the root entry that only repeats the app's name,
// separators before the first visible entry, duplicate consecutive separators,
// and trailing separators after the last visible entry.
// `entries` is an array of { text, isSeparator, hasChildren }.
function hiddenRows(entries, atRoot, appTitle) {
  var hidden = []
  var seenItem = false
  var pendingSeparator = -1
  for (var i = 0; i < entries.length; i++) {
    var entry = entries[i] || {}
    if (atRoot && i === 0 && entry.hasChildren
      && canScanLabel(appTitle) && canScanLabel(entry.text)
      && text(entry.text) === text(appTitle)) {
      hidden.push(true)
    } else if (entry.isSeparator) {
      hidden.push(true)
      if (seenItem && pendingSeparator < 0)
        pendingSeparator = i
    } else {
      if (pendingSeparator >= 0) {
        hidden[pendingSeparator] = false
        pendingSeparator = -1
      }
      seenItem = true
      hidden.push(false)
    }
  }
  return hidden
}

// The keyboard/pointer cursor stops on rows that can be activated: shown,
// not a separator, enabled. Returns the row index for each stop.
function cursorStops(entries, hidden) {
  var stops = []
  for (var i = 0; i < entries.length; i++) {
    var entry = entries[i] || {}
    if (hidden[i] || entry.isSeparator || entry.enabled === false) continue
    stops.push(i)
  }
  return stops
}

// The next tray item with a menu, for Tab/Shift-Tab between app menus.
// `hasMenu` is an array of booleans, one per tray item; -1 when there is none.
function adjacentMenu(hasMenu, current, direction) {
  var count = hasMenu.length
  if (count === 0) return -1
  var step = direction < 0 ? -1 : 1
  for (var n = 1; n < count; n++) {
    var index = ((current + step * n) % count + count) % count
    if (hasMenu[index]) return index
  }
  return -1
}

// The Id omarchy-tray-context-menu (Omarchy 4.6) finds an item by. The app
// chooses it, so only a bounded Id without control characters reaches the
// helper's argv; "" means none does.
var CONTEXT_MENU_ID_MAX = 255

function contextMenuId(item) {
  var id = item ? item.id : ""
  if (typeof id !== "string" || id.length === 0 || id.length > CONTEXT_MENU_ID_MAX) return ""
  for (var i = 0; i < id.length; i++) {
    var code = id.charCodeAt(i)
    if (code < 0x20 || (code >= 0x7f && code <= 0x9f)) return ""
  }
  return id
}

if (typeof module !== "undefined") {
  module.exports = {
    appKind: appKind,
    windowApp: windowApp,
    appWindow: appWindow,
    showWindowEntry: showWindowEntry,
    customGlyph: customGlyph,
    replacementGlyph: replacementGlyph,
    fallbackGlyph: fallbackGlyph,
    primaryClickOpensMenu: primaryClickOpensMenu,
    warpState: warpState,
    warpArtwork: warpArtwork,
    tooltipText: tooltipText,
    iconSource: iconSource,
    iconIsSymbolic: iconIsSymbolic,
    ICON_URL_MAX: ICON_URL_MAX,
    MENU_LABEL_MAX: MENU_LABEL_MAX,
    menuLabel: menuLabel,
    hiddenRows: hiddenRows,
    cursorStops: cursorStops,
    adjacentMenu: adjacentMenu,
    CONTEXT_MENU_ID_MAX: CONTEXT_MENU_ID_MAX,
    contextMenuId: contextMenuId
  }
}

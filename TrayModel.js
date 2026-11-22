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
  steam: ["steam"],
  remmina: ["remmina", "org.remmina.remmina"],
  chatgpt: ["chatgpt", "openai"],
  warp: ["warp-taskbar", "cloudflare-warp", "cloudflare"]
}

function text(value) {
  return String(value === undefined || value === null ? "" : value).trim().toLowerCase()
}

function nameMatches(value, name) {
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
var WINDOW_APPS = {
  spotify: { names: ["spotify"], windowClass: "spotify", showEntry: "show spotify" }
}

function windowApp(item) {
  if (!item) return null
  var fields = [item.id, item.title]
  for (var f = 0; f < fields.length; f++) {
    for (var kind in WINDOW_APPS) {
      var app = WINDOW_APPS[kind]
      for (var n = 0; n < app.names.length; n++) {
        if (nameMatches(fields[f], app.names[n])) return app
      }
    }
  }
  return null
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
    if (!entry.isSeparator && entry.enabled !== false && text(entry.text) === app.showEntry) return i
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

// WARP advertises Activate, but its useful tray surface is the menu. Apps
// drawn with a glyph and menu-only items open their menu on left-click too.
function primaryClickOpensMenu(item) {
  return !!item && (appKind(item) !== "" || item.onlyMenu === true)
}

// WARP ships white PNGs without a symbolic icon name.
function monochrome(item) {
  return appKind(item) === "warp"
}

function warpConnectionIcon(item) {
  var icon = String(item && item.icon || "")
  if (appKind(item) !== "warp") return icon
  // WARP bakes a red badge into its attention PNGs. Render that badge separately
  // so tinting the white connection shape cannot erase the notification color.
  return icon.replace(/\/attention(_disconnected)?\.png(?=\?|$)/, function(match, disconnected) {
    return disconnected ? "/disconnected.png" : "/connected.png"
  })
}

// The bar tooltip text for a tray item: its tooltip title, else its Title
// or Id. All three come from the app, unbounded; Tray.qml caps the text with
// FoamyText.tooltip() before the host sizes its popup to it.
function tooltipText(item) {
  if (!item) return ""
  return String(item.tooltipTitle || item.title || item.id || "")
}

// An app's icon as an Image source, or "" for no icon: its tray icon on
// the bar (IconName, IconPixmap) or a menu entry's icon (DBusMenu
// icon-name, icon-data). Both come from the app, and the shell loads them
// on its UI thread. Quickshell hands them over as
// "image://icon/<name>[?path=<dirs>]", or as "image://qspixmap/…"
// (IconPixmap) and "image://qsimage/…" (icon-data) for images it holds in
// memory. For a name, its icon provider opens an absolute path as a file,
// and when the theme has no such icon it opens <dir>/<name> from the app's
// IconThemePath. A FIFO there with no writer blocks that open and so the
// whole shell. Keep in-memory images and plain names that
// `hasThemeIcon(name)` finds in the icon theme (Quickshell's, which only
// looks in the theme directories, the user's and the system's). The app's
// ?path= fallback goes; a name the theme lacks would draw the provider's
// "missing" tile, so it gets no icon either.
var THEME_ICON_NAME = /^[A-Za-z0-9][A-Za-z0-9._+@-]{0,254}$/

function menuIcon(source, hasThemeIcon) {
  var url = String(source === undefined || source === null ? "" : source)
  if (url.indexOf("image://qsimage/") === 0 || url.indexOf("image://qspixmap/") === 0)
    return url
  if (url.indexOf("image://icon/") !== 0)
    return ""
  var name = url.slice("image://icon/".length).split("?")[0]
  return THEME_ICON_NAME.test(name) && hasThemeIcon(name) ? "image://icon/" + name : ""
}

// A menu entry's label on one line. Labels come from the app and may hold
// line breaks; a row draws one line of text, so a break would spill the
// rest over the neighbouring rows. Breaks become spaces and the row elides
// whatever does not fit. Each break run and the whitespace around it become
// one space. Split and trim, not one /\s*…\s*/ regex: that backtracks over a
// long run of spaces with no break after it (quadratic), and the label is
// app-supplied and normalized while the menu opens.
function menuLabel(value) {
  var parts = String(value === undefined || value === null ? "" : value).split(/[\r\n\u2028\u2029]+/)
  if (parts.length === 1)
    return parts[0]
  var out = trimSide(parts[0], false, true)
  for (var i = 1; i < parts.length; i++) {
    var part = trimSide(parts[i], true, i < parts.length - 1)
    // A whitespace-only line between two breaks folds into the one space.
    if (part !== "" || i === parts.length - 1)
      out += " " + part
  }
  return out
}

// `text` without leading (`start`) and/or trailing (`end`) whitespace, one
// character test at a time: linear, and Quickshell's JS has no
// trimStart/trimEnd (a /\s+$/ regex would backtrack like the one above).
function trimSide(text, start, end) {
  var from = 0
  var to = text.length
  while (start && from < to && /\s/.test(text.charAt(from)))
    from++
  while (end && to > from && /\s/.test(text.charAt(to - 1)))
    to--
  return text.substring(from, to)
}

// Menu rows the tray hides: the root entry that only repeats the app's name,
// separators leading the root menu, and the second of adjacent separators.
// `entries` is an array of { text, isSeparator, hasChildren }.
function hiddenRows(entries, atRoot, appTitle) {
  var hidden = []
  var title = text(appTitle)
  for (var i = 0; i < entries.length; i++) {
    var entry = entries[i] || {}
    var titleEntry = atRoot && i === 0 && !!entry.hasChildren && text(entry.text) === title
    var leadingSeparator = atRoot && !!entry.isSeparator && i <= 1
    var duplicateSeparator = !!entry.isSeparator && i > 0 && !!(entries[i - 1] && entries[i - 1].isSeparator)
    hidden.push(titleEntry || leadingSeparator || duplicateSeparator)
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

if (typeof module !== "undefined") {
  module.exports = {
    appKind: appKind,
    windowApp: windowApp,
    appWindow: appWindow,
    showWindowEntry: showWindowEntry,
    customGlyph: customGlyph,
    replacementGlyph: replacementGlyph,
    primaryClickOpensMenu: primaryClickOpensMenu,
    monochrome: monochrome,
    warpConnectionIcon: warpConnectionIcon,
    tooltipText: tooltipText,
    menuIcon: menuIcon,
    menuLabel: menuLabel,
    hiddenRows: hiddenRows,
    cursorStops: cursorStops,
    adjacentMenu: adjacentMenu
  }
}

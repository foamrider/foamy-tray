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
  // A URL past ICON_URL_MAX is no icon the tray draws: not worth a regex.
  if (icon.length > ICON_URL_MAX || appKind(item) !== "warp") return icon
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
// "missing" tile, so it gets no icon either. The bar also shows a tray
// icon named by an absolute path, once it has checked the file (iconFile).
var THEME_ICON_NAME = /^[A-Za-z0-9][A-Za-z0-9._+@-]{0,254}$/
// The longest icon URL the tray looks into. A longer one holds no name it
// takes (at most 255 characters for a theme name, 1024 for a file, 4095
// for an IconThemePath), and the app's string can be megabytes long: it is
// refused before any search or split, which run on the UI thread.
var ICON_URL_MAX = 8192

function menuIcon(source, hasThemeIcon) {
  var url = String(source === undefined || source === null ? "" : source)
  if (url.length > ICON_URL_MAX)
    return ""
  if (url.indexOf("image://qsimage/") === 0 || url.indexOf("image://qspixmap/") === 0)
    return url
  if (url.indexOf("image://icon/") !== 0)
    return ""
  var name = url.slice("image://icon/".length).split("?")[0]
  return THEME_ICON_NAME.test(name) && hasThemeIcon(name) ? "image://icon/" + name : ""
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

// The file a tray icon names by its absolute path, or "". Quickshell hands
// it over as "image://icon/<path>", with "?path=<IconThemePath>" when the
// app sets one. The bar drops that suffix, so Quickshell opens <path>
// itself (and the names of iconFileNames), never a file in that directory.
// Only a path the check can name exactly as Qt opens it is taken: Qt drops
// "." and ".." parts before it opens a path, where the kernel follows a
// symlink before "..", so the check could see another file; and the image
// URL must give Quickshell the same path back, so only plain characters
// (those of THEME_ICON_NAME) pass, with no empty part. At most 1024
// characters in 24 parts keep the check's command short, as it names every
// folder above the file (iconFilePaths); WARP's path has 75 in 9. Nothing
// under /sys, /proc or /dev: their files are kernel attributes and devices
// owned by root, and reading one can block or wake a device (sysfs reports
// such a file as 4096 bytes). Links and ".." are refused, so the first
// part tells.
var ICON_FILE_PART = /^[A-Za-z0-9._+@-]{1,255}$/
var KERNEL_FOLDERS = ["sys", "proc", "dev"]

function iconFile(source) {
  var url = String(source === undefined || source === null ? "" : source)
  if (url.length > ICON_URL_MAX || url.indexOf("image://icon//") !== 0)
    return ""
  var path = url.slice("image://icon/".length)
  var query = path.indexOf("?path=")
  if (query >= 0)
    path = path.slice(0, query)
  if (path.length > 1024)
    return ""
  var parts = path.split("/").slice(1)
  if (parts.length > 24 || KERNEL_FOLDERS.indexOf(parts[0]) >= 0)
    return ""
  for (var i = 0; i < parts.length; i++) {
    if (!ICON_FILE_PART.test(parts[i]) || parts[i] === "." || parts[i] === "..")
      return ""
  }
  return path
}

// The files Qt opens for an icon file: the file and, on a screen scaled
// above 1, the first of its @Nx names that exists (N from the scale rounded
// up, at most 9, down to 2). Qt puts "@Nx" before the last dot of the whole
// path, even a dot in a folder name, and before the ".9" of a ".9.png".
// The check takes all eight, whatever the scale, as screens come and go.
function iconFileNames(path) {
  var dot = path.lastIndexOf(".")
  if (dot < 0)
    dot = path.length
  else if (dot >= 2 && path.slice(dot - 2, dot) === ".9")
    dot -= 2
  var names = [path]
  for (var n = 2; n <= 9; n++)
    names.push(path.slice(0, dot) + "@" + n + "x" + path.slice(dot))
  return names
}

// The largest icon file the bar opens, in bytes. Quickshell reads and
// decodes the whole file on the shell's UI thread as the icon loads, for an
// icon drawn about 12 px wide. WARP's PNGs are under 1 KB, and of 33,117
// theme and app icons on an Omarchy system only five, of 512 and 1024 px,
// are larger.
var ICON_FILE_BYTES = 262144

// `name` and every folder above it, up to "/".
function pathChain(name) {
  var chain = []
  for (var end = name.length; end > 0; end = name.lastIndexOf("/", end - 1))
    chain.push(name.slice(0, end))
  chain.push("/")
  return chain
}

// What the check of an icon file stats, each once: the file, its @Nx names
// and every folder above them.
function iconFilePaths(path) {
  var paths = []
  iconFileNames(path).forEach(function (name) {
    pathChain(name).forEach(function (entry) {
      if (paths.indexOf(entry) < 0)
        paths.push(entry)
    })
  })
  return paths
}

// The check of an icon file before the bar opens it, run outside the shell.
// stat never opens a file, so a FIFO or a device can't hold it, and it
// shows a symlink as one, not what it points to. It prints a line per path
// it finds: the type and mode in hex, the owner's uid, the size and the
// path (locale-free). timeout bounds the run: TERM at 5 s, KILL a second
// later.
function iconFileCommand(path) {
  return ["timeout", "--kill-after=1s", "5s", "stat", "--format=%f %u %s %n", "--"].concat(iconFilePaths(path))
}

// The most output the check keeps (FoamyBoundedCollector, in characters).
// A path within iconFile's bounds gives stat at most 217 paths (9 names, 24
// folders of the file, 23 more for each @Nx name when the last dot is in
// the first folder), each line at most 1069 characters: about 232,000.
// Longer output is no stat the tray knows, and the file is refused.
var ICON_FILE_OUTPUT_LIMIT = 262144

// Whether the check's output (iconFileCommand) lets the bar open `path`:
// root alone can change the file and what Qt may open beside it. The file
// is a regular file of 1 to ICON_FILE_BYTES bytes that others may read,
// owned by root and writable by no one else, and so is each of its @Nx
// names that exists; every folder above them is a folder owned by root and
// writable by no one else, so a symlink anywhere refuses. The file and its
// folders must all be there. An @Nx name stat did not find has no line,
// and Qt, which tests it the same way, doesn't open it either. A line that
// doesn't parse, or names a path the check wasn't asked about, refuses.
var ICON_FILE_LINE = /^([0-9a-f]{1,8}) ([0-9]{1,10}) ([0-9]{1,20}) (\/.*)$/
// The mode's type bits (S_IFMT): a regular file (S_IFREG), a folder
// (S_IFDIR). Then the group and other write bits (022), which also show
// an ACL's mask, and the other read bit (004).
var MODE_TYPE = 0xf000
var MODE_FILE = 0x8000
var MODE_FOLDER = 0x4000
var MODE_SHARED_WRITE = 0x12
var MODE_OTHER_READ = 0x4

function iconFileSafe(path, output) {
  var names = iconFileNames(path)
  var paths = iconFilePaths(path)
  var allowed = {}
  var lines = String(output === undefined || output === null ? "" : output).split("\n")
  for (var i = 0; i < lines.length; i++) {
    if (lines[i] === "")
      continue
    var line = ICON_FILE_LINE.exec(lines[i])
    if (!line || paths.indexOf(line[4]) < 0 || allowed[line[4]] !== undefined)
      return false
    var mode = parseInt(line[1], 16)
    var size = Number(line[3])
    var rootOnly = line[2] === "0" && (mode & MODE_SHARED_WRITE) === 0
    if (names.indexOf(line[4]) >= 0)
      allowed[line[4]] = rootOnly && (mode & MODE_TYPE) === MODE_FILE && (mode & MODE_OTHER_READ) !== 0 && size > 0 && size <= ICON_FILE_BYTES
    else
      allowed[line[4]] = rootOnly && (mode & MODE_TYPE) === MODE_FOLDER
  }
  return pathChain(path).every(function (entry) {
    return allowed[entry] === true
  }) && Object.keys(allowed).every(function (entry) {
    return allowed[entry]
  })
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
  var title = text(appTitle)
  var seenItem = false
  var pendingSeparator = -1
  for (var i = 0; i < entries.length; i++) {
    var entry = entries[i] || {}
    if (atRoot && i === 0 && !!entry.hasChildren && text(entry.text) === title) {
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
    iconIsSymbolic: iconIsSymbolic,
    iconFile: iconFile,
    ICON_FILE_BYTES: ICON_FILE_BYTES,
    ICON_URL_MAX: ICON_URL_MAX,
    iconFileCommand: iconFileCommand,
    ICON_FILE_OUTPUT_LIMIT: ICON_FILE_OUTPUT_LIMIT,
    iconFileSafe: iconFileSafe,
    MENU_LABEL_MAX: MENU_LABEL_MAX,
    menuLabel: menuLabel,
    hiddenRows: hiddenRows,
    cursorStops: cursorStops,
    adjacentMenu: adjacentMenu
  }
}

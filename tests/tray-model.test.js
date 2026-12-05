#!/usr/bin/env node
// Unit tests for TrayModel.js: app matching (id, then title, never tooltip),
// WARP icon handling, trusted icon sources, hidden menu rows, cursor
// stops and Tab between menus.
"use strict"
const assert = require("node:assert/strict")
const path = require("node:path")
const Model = require(path.join(__dirname, "..", "TrayModel.js"))

let passed = 0
function test(name, body) {
  body()
  passed++
  console.log("PASS: " + name)
}

// Ids and titles seen on a real session (busctl, read-only).
const warp = { id: "8F2qtUGjGB", title: "warp-taskbar", icon: "image://icon//usr/lib/warp/data/flutter_assets/assets/tray_icons/pngs/attention.png" }
const steam = { id: "steam", title: "Steam", icon: "steam_tray_mono" }
const remmina = { id: "remmina-icon", title: "Remmina", icon: "org.remmina.Remmina-status" }
const spotify = { id: "spotify-client", title: "spotify", tooltipTitle: "Warpaint – Love Is To Die" }

test("matches by status-notifier id", () => {
  assert.equal(Model.appKind(steam), "steam")
  assert.equal(Model.appKind(remmina), "remmina")
  assert.equal(Model.appKind({ id: "cloudflare-warp" }), "warp")
})

test("falls back to the title when the id is random or generic", () => {
  assert.equal(Model.appKind(warp), "warp")
  assert.equal(Model.appKind({ id: "chrome_status_icon_1", title: "ChatGPT" }), "chatgpt")
  assert.equal(Model.appKind({ id: "x", title: "Cloudflare WARP" }), "warp")
})

test("never matches on the tooltip", () => {
  assert.equal(Model.appKind(spotify), "spotify")
  assert.equal(Model.appKind({ id: "qbittorrent", title: "qBittorrent", tooltipTitle: "Steam deck image" }), "")
  assert.equal(Model.replacementGlyph(spotify), "")
  assert.equal(Model.primaryClickOpensMenu(spotify), false)
})

test("needs a whole word, not a substring", () => {
  assert.equal(Model.appKind({ id: "warpinator", title: "Warpinator" }), "")
  assert.equal(Model.appKind({ id: "steamboat" }), "")
  assert.equal(Model.appKind({ id: "upstream-sync", title: "Upstream sync" }), "")
  assert.equal(Model.appKind({ id: "my-steam" }), "")
  assert.equal(Model.appKind(null), "")
  assert.equal(Model.appKind({}), "")
})

test("special cases keep their glyphs and click behaviour", () => {
  assert.equal(Model.replacementGlyph(steam), "\u{f1b6}")
  assert.equal(Model.replacementGlyph(remmina), "\u{eb3a}")
  assert.equal(Model.replacementGlyph({ id: "chrome_status_icon_1", title: "ChatGPT" }), "\u{ec81}")
  assert.equal(Model.replacementGlyph(warp), "")
  assert.equal(Model.primaryClickOpensMenu(warp), true)
  assert.equal(Model.primaryClickOpensMenu(steam), true)
  assert.equal(Model.primaryClickOpensMenu({ id: "nm-applet", onlyMenu: true }), true)
  assert.equal(Model.primaryClickOpensMenu({ id: "nm-applet", onlyMenu: false }), false)
})

test("a recognized tray ID selects the fallback, state and click action before the title", () => {
  const icon = "image://icon//usr/lib/warp/icons/disconnected.png"
  const vpn = { id: "cloudflare-warp", title: "1Password", icon }
  const password = { id: "1Password_status_icon_1", title: "warp-taskbar", icon }
  assert.equal(Model.fallbackGlyph(vpn), "\u{e792}")
  assert.equal(Model.warpState(vpn), "disconnected")
  assert.equal(Model.primaryClickOpensMenu(vpn), true)
  assert.equal(Model.windowApp({ ...password, title: "Spotify" }), null)
  assert.equal(Model.primaryClickOpensMenu({ ...spotify, title: "Steam" }), false)
  assert.equal(Model.fallbackGlyph(password), "")
  assert.equal(Model.warpState(password), "")
  assert.equal(Model.primaryClickOpensMenu(password), false)
  assert.equal(Model.primaryClickOpensMenu({ ...password, onlyMenu: true }), true)
})

test("only WARP's known path basenames describe connection and attention", () => {
  for (const state of ["connected", "disconnected", "attention", "attention_disconnected"]) {
    const icon = "image://icon//usr/lib/warp/icons/" + state + ".png?path=/tmp/other"
    assert.equal(Model.warpState({ ...warp, icon }), state)
    assert.equal(Model.warpState({ ...steam, icon }), "")
  }
  for (const icon of ["image://icon/attention.png", "image://icon/warp?path=/a/connected.png",
    "image://icon//a/unconnected.png", "image://icon//" + "z".repeat(Model.ICON_URL_MAX) + "/attention.png"])
    assert.equal(Model.warpState({ ...warp, icon }), "")
})

test("WARP state selects only the two package-owned images", () => {
  const root = "file:///usr/lib/warp/data/flutter_assets/assets/tray_icons/pngs/"
  for (const [state, filename] of [["connected", "connected.png"], ["attention", "connected.png"],
    ["disconnected", "disconnected.png"], ["attention_disconnected", "disconnected.png"]])
    assert.equal(Model.warpArtwork(state), root + filename)
  for (const state of ["", "/tmp/connected.png", "unknown"]) assert.equal(Model.warpArtwork(state), "")
})

const rows = [
  { text: "Steam", hasChildren: true },
  { isSeparator: true },
  { text: "Store" },
  { isSeparator: true },
  { isSeparator: true },
  { text: "Offline", enabled: false },
  { text: "Exit" }
]

test("hides the title entry and leading, duplicate and trailing separators", () => {
  assert.deepEqual(Model.hiddenRows(rows, true, "Steam"), [true, true, false, false, true, false, false])
  assert.deepEqual(Model.hiddenRows(rows, false, "Steam"), [false, false, false, false, true, false, false])
  // A divider at index 1 stays visible when index 0 is a visible item.
  assert.deepEqual(Model.hiddenRows(rows, true, "Other app"), [false, false, false, false, true, false, false])
  assert.deepEqual(
    Model.hiddenRows([{ text: "Show App" }, { isSeparator: true }, { text: "Quit" }], true, "App"),
    [false, false, false]
  )
  // Multiple leading separators (after a hidden title or at the start) and trailing separators are hidden.
  assert.deepEqual(
    Model.hiddenRows(
      [{ text: "Steam", hasChildren: true }, { isSeparator: true }, { isSeparator: true }, { text: "Store" }, { isSeparator: true }, { isSeparator: true }],
      true,
      "Steam"
    ),
    [true, true, true, false, true, true]
  )
  assert.deepEqual(
    Model.hiddenRows([{ isSeparator: true }, { text: "Online" }, { isSeparator: true }, { isSeparator: true }, { isSeparator: true }, { text: "Away" }, { isSeparator: true }], false, "Steam"),
    [true, false, false, true, true, false, true]
  )
  assert.deepEqual(Model.hiddenRows([{ isSeparator: true }, { isSeparator: true }], true, "App"), [true, true])
  assert.deepEqual(Model.hiddenRows([{ text: "Steam", hasChildren: true }, { isSeparator: true }], true, "Steam"), [true, true])
})

test("an oversized title or submenu label stays available to open", () => {
  const title = "x".repeat(8192)
  const hidden = (label, app) => Model.hiddenRows([{ text: label, hasChildren: true }], true, app)
  assert.deepEqual(hidden(title.toUpperCase(), title), [true])
  assert.deepEqual(hidden(title + " ", title), [false])
  assert.deepEqual(hidden(title, " " + title), [false])
  assert.deepEqual(hidden(title + "y", title + "y"), [false])
})

test("the cursor stops on shown, enabled, non-separator rows", () => {
  const hidden = Model.hiddenRows(rows, true, "Steam")
  assert.deepEqual(Model.cursorStops(rows, hidden), [2, 6])
  assert.deepEqual(Model.cursorStops([], []), [])
})

test("Tab moves to the adjacent tray item that has a menu", () => {
  assert.equal(Model.adjacentMenu([true, false, true], 0, 1), 2)
  assert.equal(Model.adjacentMenu([true, false, true], 2, 1), 0)
  assert.equal(Model.adjacentMenu([true, false, true], 0, -1), 2)
  assert.equal(Model.adjacentMenu([true, true, true], 1, -1), 0)
  assert.equal(Model.adjacentMenu([true], 0, 1), -1)
  assert.equal(Model.adjacentMenu([true, false], 0, 1), -1)
  assert.equal(Model.adjacentMenu([], 0, 1), -1)
})

test("Spotify left-click shows its window, not a menu", () => {
  const app = Model.windowApp(spotify)
  assert.ok(app)
  assert.equal(Model.windowApp({ id: "x", title: "Spotify" }), app)
  assert.equal(Model.windowApp(steam), null)
  assert.equal(Model.windowApp({ id: "spotifyd" }), null)
  assert.equal(Model.windowApp(null), null)
})

test("the app's most recently focused window wins", () => {
  const app = Model.windowApp(spotify)
  const windows = [
    { wmClass: "firefox", address: "0x1", focusOrder: 0 },
    { wmClass: "Spotify", address: "0x2", focusOrder: 4 },
    { wmClass: "Spotify", address: "0x3", focusOrder: 2 },
    { wmClass: "Spotify", address: "", focusOrder: 1 }
  ]
  assert.equal(Model.appWindow(app, windows).address, "0x3")
  // Quickshell's HyprlandToplevel.address has no 0x prefix.
  assert.equal(Model.appWindow(app, [{ wmClass: "Spotify", address: "558a4fde4210" }]).address, "0x558a4fde4210")
  assert.equal(Model.appWindow(app, [{ wmClass: "firefox", address: "0x1" }]), null)
  assert.equal(Model.appWindow(app, []), null)
  assert.equal(Model.appWindow(null, windows), null)
  // The address goes into a Hyprland dispatch expression: anything but hex
  // digits is never returned, even for the most recently focused window.
  for (const address of ['0x1" }) x("', "0xZZ", "address:0x1", "0x", "0x0x1", "1 2"])
    assert.equal(Model.appWindow(app, [{ wmClass: "Spotify", address, focusOrder: 0 }]), null, JSON.stringify(address))
  const mixed = [
    { wmClass: "Spotify", address: '0x1" }) x("', focusOrder: 0 },
    { wmClass: "Spotify", address: "AB12", focusOrder: 3 }
  ]
  assert.equal(Model.appWindow(app, mixed).address, "0xAB12")
})

test("finds the menu entry that shows the window", () => {
  const app = Model.windowApp(spotify)
  // Spotify's real menu (busctl, read-only).
  const entries = [
    { text: "Minimize to Tray" },
    { text: "Show Spotify" },
    { isSeparator: true },
    { text: "Exit" }
  ]
  assert.equal(Model.showWindowEntry(app, entries), 1)
  const padded = "Show Spotify".padEnd(8193)
  assert.equal(Model.showWindowEntry(app, [{ text: padded }, { text: " SHOW SPOTIFY " }]), 1)
  assert.equal(Model.showWindowEntry(app, [{ text: "Show Spotify", enabled: false }]), -1)
  assert.equal(Model.showWindowEntry(app, [{ text: "Exit" }]), -1)
  assert.equal(Model.showWindowEntry(null, entries), -1)
})

test("the glyphs setting replaces an app's icon", () => {
  const glyphs = { Spotify: "\u{f1bc}", steam: "S", remmina: "  ", warp: 3 }
  assert.equal(Model.replacementGlyph(spotify, glyphs), "\u{f1bc}")
  assert.equal(Model.replacementGlyph({ id: "x", title: "Spotify" }, glyphs), "\u{f1bc}")
  assert.equal(Model.replacementGlyph(steam, glyphs), "S")
  // Blank or non-string entries keep the built-in glyph or the app's icon.
  assert.equal(Model.replacementGlyph(remmina, glyphs), "\u{eb3a}")
  assert.equal(Model.replacementGlyph(warp, glyphs), "")
  assert.equal(Model.replacementGlyph({ id: "spotifyd" }, glyphs), "")
  assert.equal(Model.replacementGlyph(spotify, null), "")
  assert.equal(Model.replacementGlyph(spotify, ["\u{f1bc}"]), "")
})

test("tooltips are the app's text", () => {
  // The app's tooltip title, else its Title, else its Id; markup passes
  // through (the host draws plain text).
  assert.equal(Model.tooltipText(spotify), "Warpaint – Love Is To Die")
  assert.equal(Model.tooltipText(steam), "Steam")
  assert.equal(Model.tooltipText({ id: "nextcloud" }), "nextcloud")
  assert.equal(Model.tooltipText({ tooltipTitle: "Nextcloud\nSynced" }), "Nextcloud\nSynced")
  assert.equal(Model.tooltipText({ tooltipTitle: "<b>x</b>" }), "<b>x</b>")
  assert.equal(Model.tooltipText(null), "")
  assert.equal(Model.tooltipText({}), "")
})

test("menu labels stay on one line, strip control characters and cap length", () => {
  assert.equal(Model.menuLabel("Quit"), "Quit")
  assert.equal(Model.menuLabel("Offline mode\nsecond line\r\nthird"), "Offline mode second line third")
  assert.equal(Model.menuLabel("a \n\n b\u2028c\u2029d\re"), "a b c d e")
  assert.equal(Model.menuLabel("  _Open  "), "  _Open  ")
  assert.equal(Model.menuLabel(undefined), "")
  // C0/C1 control characters are stripped; tab/form-feed/vertical-tab become spaces.
  assert.equal(Model.menuLabel("Open\u0000\u0007\u001b[31m\u007f\u009f window"), "Open[31m window")
  assert.equal(Model.menuLabel("Open\twindow\vnow\f"), "Open window now ")
  // Same result as the one-regex form it replaces, on edge cases.
  const regexForm = (v) => String(v).replace(/\s*[\r\n\u2028\u2029]+\s*/g, " ")
  for (const label of ["\n", "\n\n", " \n ", "a\n", "\na", " a \n b ", "a\n \n b", "a \n\t\n \nb", "\t\n\u2028 x", "a\r\n", "x\u00a0\ny", "a\n\n\n", "  \n  \n  "]) {
    assert.equal(Model.menuLabel(label), regexForm(label), JSON.stringify(label))
  }
  // Labels are bounded to MENU_LABEL_MAX code points, ending in "…" when cut,
  // without splitting surrogate pairs or leaving trailing combining marks.
  assert.equal(Model.MENU_LABEL_MAX, 200)
  assert.equal(Model.menuLabel("A".repeat(200)), "A".repeat(200))
  assert.equal(Model.menuLabel("A".repeat(201)), "A".repeat(199) + "…")
  assert.equal(Model.menuLabel("A".repeat(199) + "😀"), "A".repeat(199) + "😀")
  assert.equal(Model.menuLabel("A".repeat(199) + "😀B"), "A".repeat(199) + "…")
  assert.equal(Model.menuLabel("A".repeat(198) + "e\u0301B"), "A".repeat(198) + "…")
  assert.equal(Model.menuLabel("Item\n" + " ".repeat(500) + "X"), "Item X")
  // Bounded work and output on huge app-supplied labels.
  const started = Date.now()
  const hugeSpaces = Model.menuLabel("Item" + " ".repeat(400000) + "X")
  assert.equal([...hugeSpaces].length, Model.MENU_LABEL_MAX)
  assert.ok(hugeSpaces.endsWith("…"))
  const hugeBreakSpaces = Model.menuLabel("Item\n" + " ".repeat(400000) + "X")
  assert.ok([...hugeBreakSpaces].length <= Model.MENU_LABEL_MAX && hugeBreakSpaces.endsWith("…"))
  assert.ok(Date.now() - started < 100, `took ${Date.now() - started} ms`)
  assert.equal(Model.menuLabel(null), "")
  assert.equal(Model.menuLabel(3), "3")
})

test("menu icons keep in-memory images and names the icon theme has", () => {
  const theme = new Set(["document-open", "org.remmina.Remmina-status", "list-add-symbolic", "foamy-fifo", "a".repeat(255), "a".repeat(256)])
  const asked = []
  const hasThemeIcon = (name) => {
    asked.push(name)
    return theme.has(name)
  }
  const cases = [
    // [Quickshell's source, expected Image source]
    ["image://qsimage/12/3", "image://qsimage/12/3"],
    ["image://qspixmap/4", ""],
    ["image://qsimage//tmp/a.png", ""],
    ["image://qsimage/1/2?path=/tmp", ""],
    ["image://icon/document-open", "image://icon/document-open"],
    ["image://icon/org.remmina.Remmina-status", "image://icon/org.remmina.Remmina-status"],
    ["image://icon/list-add-symbolic?fallback=list-add", "image://icon/list-add-symbolic"],
    // The app's IconThemePath fallback opens <dir>/<name>: dropped.
    ["image://icon/foamy-fifo?path=/tmp/icons", "image://icon/foamy-fifo"],
    // Only in the app's directory: no icon rather than the "missing" tile.
    ["image://icon/app-only-icon?path=/opt/app/icons", ""],
    ["image://icon/app-only-icon", ""],
    // Paths and anything that is not a plain theme name: no icon.
    ["image://icon//tmp/fifo.png", ""],
    ["image://icon//tmp/fifo.png?path=/tmp", ""],
    ["image://icon/../../tmp/fifo", ""],
    ["image://icon/a/b", ""],
    ["image://icon/%2Ftmp%2Ffifo", ""],
    ["image://icon/:/qt-resource", ""],
    ["image://icon/.hidden", ""],
    ["image://icon/", ""],
    ["image://icon/?path=/tmp", ""],
    ["image://icon/" + "a".repeat(256), ""],
    ["image://icon/" + "a".repeat(255), "image://icon/" + "a".repeat(255)],
    ["file:///tmp/fifo.png", ""],
    ["/tmp/fifo.png", ""],
    ["image://qsimagex/1", ""],
    ["", ""],
    [undefined, ""],
    [null, ""]
  ]
  for (const [source, expected] of cases)
    assert.equal(Model.iconSource(source, hasThemeIcon), expected, JSON.stringify(source))
  assert.equal(Model.iconSource("image://qspixmap/1/2", hasThemeIcon, "document-open"), "image://icon/document-open")
  assert.equal(Model.iconSource("image://qspixmap/1/2", hasThemeIcon, "/tmp/document-open"), "")
  // The theme is only asked about plain names, never a path.
  assert.ok(asked.every((name) => /^[A-Za-z0-9][A-Za-z0-9._+@-]*$/.test(name) && name.length <= 255), JSON.stringify(asked))
})

test("a huge icon URL is refused before any work on it", () => {
  // An app's IconName can be megabytes long, and the tray reads its icons
  // on the shell's UI thread. Split up, these 16 million characters took
  // about 250 ms here.
  const huge = "image://icon/" + "/?".repeat(8e6)
  const started = Date.now()
  assert.equal(Model.iconSource(huge, () => true), "")
  assert.equal(Model.iconIsSymbolic(huge + "-symbolic"), false)
  assert.ok(Date.now() - started < 50, `took ${Date.now() - started} ms`)
  // Up to the bound, a URL is read as before.
  const atBound = "image://icon/document-open?path=/" + "a".repeat(Model.ICON_URL_MAX - "image://icon/document-open?path=/".length)
  assert.equal(atBound.length, Model.ICON_URL_MAX)
  assert.equal(Model.iconSource(atBound, () => true), "image://icon/document-open")
  assert.equal(Model.iconSource(atBound + "a", () => true), "")
  const symbolic = "image://icon/" + "a".repeat(Model.ICON_URL_MAX - "image://icon/".length - "-symbolic".length) + "-symbolic"
  assert.equal(symbolic.length, Model.ICON_URL_MAX)
  assert.equal(Model.iconIsSymbolic(symbolic), true)
  assert.equal(Model.iconIsSymbolic("a" + symbolic), false)
  assert.equal(Model.iconIsSymbolic("image://icon/list-add-symbolic?fallback=list-add"), true)
  assert.equal(Model.iconIsSymbolic("image://icon/list-add"), false)
})

test("only a bounded, printable tray Id reaches the context-menu helper", () => {
  assert.equal(Model.contextMenuId({ id: "wine-0x200d4-0" }), "wine-0x200d4-0")
  assert.equal(Model.contextMenuId({ id: "-x" }), "-x")
  const atBound = "a".repeat(Model.CONTEXT_MENU_ID_MAX)
  assert.equal(Model.contextMenuId({ id: atBound }), atBound)
  assert.equal(Model.contextMenuId({ id: atBound + "a" }), "")
  for (const id of ["", "a\nb", "a\u0000b", "tab\t", "del\u007f", "c1\u009b", 7, null, undefined])
    assert.equal(Model.contextMenuId({ id }), "", JSON.stringify(id))
  assert.equal(Model.contextMenuId(null), "")
})

console.log("RESULT: " + passed + " tray model tests passed")

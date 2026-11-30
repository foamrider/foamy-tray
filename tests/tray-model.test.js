#!/usr/bin/env node
// Unit tests for TrayModel.js: app matching (id, then title, never tooltip),
// WARP icon handling, the check of tray icon files, hidden menu rows, cursor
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
const warp = { id: "8F2qtUGjGB", title: "warp-taskbar", icon: "/usr/lib/warp/data/flutter_assets/assets/tray_icons/pngs/attention.png" }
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
  assert.equal(Model.appKind(spotify), "")
  assert.equal(Model.appKind({ id: "qbittorrent", title: "qBittorrent", tooltipTitle: "Steam deck image" }), "")
  assert.equal(Model.monochrome(spotify), false)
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
  assert.equal(Model.monochrome(warp), true)
  assert.equal(Model.monochrome(steam), false)
})

test("WARP attention icons drop the baked-in badge", () => {
  assert.equal(Model.warpConnectionIcon(warp), "/usr/lib/warp/data/flutter_assets/assets/tray_icons/pngs/connected.png")
  const off = Object.assign({}, warp, { icon: "image://icon/x/attention_disconnected.png?path=/y" })
  assert.equal(Model.warpConnectionIcon(off), "image://icon/x/disconnected.png?path=/y")
  const plain = Object.assign({}, warp, { icon: "/a/connected.png" })
  assert.equal(Model.warpConnectionIcon(plain), "/a/connected.png")
  // Other apps keep their icon untouched, even one named attention.png.
  assert.equal(Model.warpConnectionIcon({ id: "other", title: "warpaint", icon: "/a/attention.png" }), "/a/attention.png")
  // So does an icon URL past the bound the tray reads (Model.ICON_URL_MAX).
  const huge = Object.assign({}, warp, { icon: "/" + "a".repeat(Model.ICON_URL_MAX) + "/attention.png" })
  assert.equal(Model.warpConnectionIcon(huge), huge.icon)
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
    ["image://qspixmap/4", "image://qspixmap/4"],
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
    assert.equal(Model.menuIcon(source, hasThemeIcon), expected, JSON.stringify(source))
  // The theme is only asked about plain names, never a path.
  assert.ok(asked.every((name) => /^[A-Za-z0-9][A-Za-z0-9._+@-]*$/.test(name) && name.length <= 255), JSON.stringify(asked))
})

test("a tray icon named by an absolute path is a file the bar can check exactly", () => {
  const cases = [
    // [Quickshell's source, the file the bar checks and opens]
    // WARP on a real session: an IconName path, no IconThemePath.
    ["image://icon//usr/lib/warp/data/flutter_assets/assets/tray_icons/pngs/disconnected.png", "/usr/lib/warp/data/flutter_assets/assets/tray_icons/pngs/disconnected.png"],
    // The app's icon directory is dropped: Quickshell then opens the path alone.
    ["image://icon//opt/app/icon.png?path=/opt/app/icons", "/opt/app/icon.png"],
    ["image://icon//home/u/.local/share/app/tray_icon-2+@x.svg", "/home/u/.local/share/app/tray_icon-2+@x.svg"],
    ["image://icon//a/" + "b".repeat(255), "/a/" + "b".repeat(255)],
    ["image://icon//a/" + "b".repeat(256), ""],
    // At most 1024 characters in 24 parts.
    ["image://icon/" + ("/" + "a".repeat(255)).repeat(4), ("/" + "a".repeat(255)).repeat(4)],
    ["image://icon/" + ("/" + "a".repeat(204)).repeat(5), ""],
    ["image://icon/" + "/a".repeat(24), "/a".repeat(24)],
    ["image://icon/" + "/a".repeat(25), ""],
    // Kernel attributes and devices: reading one can block or wake a device.
    ["image://icon//sys/power/wakeup_count", ""],
    ["image://icon//sys/class/hwmon/hwmon0/temp1_input", ""],
    ["image://icon//proc/bus/pci/00/00.0", ""],
    ["image://icon//dev/shm/icon.png", ""],
    ["image://icon//sys", ""],
    // Only as the first part: other folders may have these names.
    ["image://icon//usr/share/sys/icon.png", "/usr/share/sys/icon.png"],
    ["image://icon//system/icon.png", "/system/icon.png"],
    ["image://icon//devices/icon.png", "/devices/icon.png"],
    // Theme names, the app's icon directory and in-memory images: no file to check.
    ["image://icon/document-open", ""],
    ["image://icon/foamy-dir-icon?path=/tmp/icons", ""],
    ["image://qspixmap/4", ""],
    ["image://qsimage/12/3", ""],
    // Qt drops "." and ".." before it opens a path; the kernel follows a symlink first.
    ["image://icon//tmp/link/../icon.png", ""],
    ["image://icon//tmp/./icon.png", ""],
    ["image://icon//tmp/icons/..", ""],
    // An empty part, or a character the image URL could change on the way.
    ["image://icon///tmp/icon.png", ""],
    ["image://icon//tmp/icons/", ""],
    ["image://icon//", ""],
    ["image://icon//tmp/my icon.png", ""],
    ["image://icon//tmp/%2e%2e/icon.png", ""],
    ["image://icon//tmp/icon.png#x", ""],
    ["image://icon//tmp/icon.png?fallback=x", ""],
    ["image://icon//tmp/ikon-ø.png", ""],
    ["image://icon//tmp/a\nb.png", ""],
    ["file:///tmp/icon.png", ""],
    ["/tmp/icon.png", ""],
    ["", ""],
    [undefined, ""],
    [null, ""]
  ]
  for (const [source, expected] of cases)
    assert.equal(Model.iconFile(source), expected, JSON.stringify(source))
})

test("a huge icon URL is refused before any work on it", () => {
  // An app's IconName can be megabytes long, and the tray reads its icons
  // on the shell's UI thread. Split up, these 16 million characters took
  // about 250 ms here.
  const huge = "image://icon/" + "/?".repeat(8e6)
  const started = Date.now()
  assert.equal(Model.iconFile(huge), "")
  assert.equal(Model.menuIcon(huge, () => true), "")
  assert.equal(Model.iconIsSymbolic(huge + "-symbolic"), false)
  assert.ok(Date.now() - started < 50, `took ${Date.now() - started} ms`)
  // Up to the bound, a URL is read as before.
  const atBound = "image://icon/document-open?path=/" + "a".repeat(Model.ICON_URL_MAX - "image://icon/document-open?path=/".length)
  assert.equal(atBound.length, Model.ICON_URL_MAX)
  assert.equal(Model.menuIcon(atBound, () => true), "image://icon/document-open")
  assert.equal(Model.menuIcon(atBound + "a", () => true), "")
  const symbolic = "image://icon/" + "a".repeat(Model.ICON_URL_MAX - "image://icon/".length - "-symbolic".length) + "-symbolic"
  assert.equal(symbolic.length, Model.ICON_URL_MAX)
  assert.equal(Model.iconIsSymbolic(symbolic), true)
  assert.equal(Model.iconIsSymbolic("a" + symbolic), false)
  assert.equal(Model.iconIsSymbolic("image://icon/list-add-symbolic?fallback=list-add"), true)
  assert.equal(Model.iconIsSymbolic("image://icon/list-add"), false)
})

test("the check keeps all that stat prints for a path the bar takes", () => {
  // The worst path within the bounds: 24 parts in 1024 characters, the only
  // dot at the start of the first folder, so each @Nx name has 23 folders
  // of its own, and the widest fields stat prints.
  const path = "/" + ["." + "a".repeat(254), "b".repeat(255), "b".repeat(255), "b".repeat(215), ...Array(20).fill("b")].join("/")
  assert.equal(path.length, 1024)
  assert.equal(Model.iconFile("image://icon/" + path), path)
  const command = Model.iconFileCommand(path)
  const paths = command.slice(command.indexOf("--") + 1)
  const output = paths.map((name) => "ffffffff 4294967295 99999999999999999999 " + name + "\n").join("")
  assert.ok(paths.length === 217 && output.length <= Model.ICON_FILE_OUTPUT_LIMIT, `${paths.length} paths, ${output.length} characters`)
})

test("the check stats the file, the @Nx files Qt opens beside it and every folder above them", () => {
  // Quickshell 0.3.2 with Qt 6.12 at scale 2 opened dir@2x.d/icon for
  // dir.d/icon and button@2x.9.png for button.9.png.
  const checked = (path) => {
    const command = Model.iconFileCommand(path)
    return command.slice(command.indexOf("--") + 1).sort()
  }
  const scaled = (before, after) => [2, 3, 4, 5, 6, 7, 8, 9].map((n) => before + "@" + n + "x" + after)
  assert.deepEqual(checked("/a/icon.png"), ["/", "/a", "/a/icon.png", ...scaled("/a/icon", ".png")].sort())
  assert.deepEqual(checked("/a.d/icon"), ["/", "/a.d", "/a.d/icon", ...scaled("/a", ".d"), ...scaled("/a", ".d/icon")].sort())
  assert.deepEqual(checked("/a/icon"), ["/", "/a", "/a/icon", ...scaled("/a/icon", "")].sort())
  assert.deepEqual(checked("/a/button.9.png"), ["/", "/a", "/a/button.9.png", ...scaled("/a/button", ".9.png")].sort())
})

test("only a file that root alone can change, in folders that root alone can change, may be opened", () => {
  const path = "/usr/lib/app/icons/connected.png"
  const folders = ["/usr/lib/app/icons", "/usr/lib/app", "/usr/lib", "/usr", "/"]
  const at2x = "/usr/lib/app/icons/connected@2x.png"
  const at9x = "/usr/lib/app/icons/connected@9x.png"
  const limit = Model.ICON_FILE_BYTES
  // stat's line for a path it found: the type and mode in hex, the owner's
  // uid, the size and the path.
  const line = (mode, uid, size, name) => mode + " " + uid + " " + size + " " + name + "\n"
  // WARP's icon on a real session: a 0644 file and 0755 folders (0555 for
  // "/"), all owned by root. `changes` replaces or (null) drops a line.
  const chain = (changes) => {
    const lines = { [path]: line("81a4", 0, 626, path) }
    for (const folder of folders)
      lines[folder] = line(folder === "/" ? "416d" : "41ed", 0, 4096, folder)
    Object.assign(lines, changes || {})
    return Object.values(lines).filter((value) => value !== null).join("")
  }
  const cases = [
    // [the check's output, whether the bar may open the file]
    [chain(), true],
    [chain({ [path]: line("81a4", 0, 1, path) }), true],
    [chain({ [path]: line("81a4", 0, limit, path) }), true],
    [chain({ [path]: line("81a4", 0, limit + 1, path) }), false],
    [chain({ [path]: line("81a4", 0, "99999999999999999999", path) }), false],
    // An empty file draws nothing, and a pseudo-file that blocks on read
    // (a tracing pipe) reports no size either.
    [chain({ [path]: line("81a4", 0, 0, path) }), false],
    // A file a user owns, that a group or others may write, that others
    // may not read, or that is no regular file.
    [chain({ [path]: line("81a4", 1000, 626, path) }), false],
    [chain({ [path]: line("81b4", 0, 626, path) }), false],
    [chain({ [path]: line("81a6", 0, 626, path) }), false],
    [chain({ [path]: line("8180", 0, 626, path) }), false],
    [chain({ [path]: line("41ed", 0, 40, path) }), false],
    [chain({ [path]: line("11a4", 0, 0, path) }), false],
    [chain({ [path]: line("a1ff", 0, 20, path) }), false],
    [chain({ [path]: line("21b6", 0, 0, path) }), false],
    // A folder a user owns, that others may write (as /tmp), that a group
    // may write, that is a symlink, or that is missing.
    [chain({ "/usr/lib/app": line("41ed", 1000, 4096, "/usr/lib/app") }), false],
    [chain({ "/usr/lib/app": line("43ff", 0, 4096, "/usr/lib/app") }), false],
    [chain({ "/usr/lib": line("41fd", 0, 4096, "/usr/lib") }), false],
    [chain({ "/usr/lib/app/icons": line("a1ff", 0, 20, "/usr/lib/app/icons") }), false],
    [chain({ "/usr": null }), false],
    [chain({ [path]: null }), false],
    // Its @Nx names: none (the usual case), files that root alone can
    // change, or anything else.
    [chain() + line("81a4", 0, 2048, at2x), true],
    [chain() + line("81a4", 0, 2048, at9x), true],
    [chain() + line("81a4", 1000, 2048, at2x), false],
    [chain() + line("11a4", 0, 0, at2x), false],
    [chain() + line("81a4", 0, limit + 1, at9x), false],
    // A line that names another path, repeats one or doesn't parse.
    [chain() + line("81a4", 0, 626, "/usr/lib/app/icons/other.png"), false],
    [chain() + line("81a4", 0, 626, path), false],
    [chain() + "stat: cannot statx\n", false],
    [chain().trim(), true],
    ["", false],
    [undefined, false]
  ]
  for (const [output, expected] of cases)
    assert.equal(Model.iconFileSafe(path, output), expected, JSON.stringify(output))
  // A dot in a folder name puts the @Nx names in other folders: those must
  // be root's too when they exist.
  const dotted = "/usr/lib/app.d/icon"
  const dottedChain = line("81a4", 0, 626, dotted) + ["/usr/lib/app.d", "/usr/lib", "/usr"].map((folder) => line("41ed", 0, 4096, folder)).join("") + line("416d", 0, 4096, "/")
  assert.equal(Model.iconFileSafe(dotted, dottedChain), true)
  assert.equal(Model.iconFileSafe(dotted, dottedChain + line("41ed", 0, 4096, "/usr/lib/app@2x.d")), true)
  assert.equal(Model.iconFileSafe(dotted, dottedChain + line("41ed", 1000, 4096, "/usr/lib/app@2x.d")), false)
})

console.log("RESULT: " + passed + " tray model tests passed")

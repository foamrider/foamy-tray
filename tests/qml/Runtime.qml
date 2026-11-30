import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "harness"
import "hostbar" as Host
import "plugin" as Foamy
import "plugin/kit"
import "plugin/TrayModel.js" as TrayModel
import "plugin/kit/FoamyText.js" as FoamyText

// Offscreen integration test, run by tests/runtime.py: the host's real
// Bar.qml (Omarchy 4.5) hosts Foamy Tray, and nine synthetic apps on a
// private D-Bus session supply tray items and DBusMenus. Covers the
// tray-section hooks (sectionHost, sectionEdge, sectionShown, tray layout,
// drag drop target), passive items, the open-panel mark, real mouse
// buttons and hover on the icons, the glyphs setting, and the menu's
// keyboard cursor, submenus, scrolling, Esc, Tab between app menus,
// activation and reset on close, real mouse clicks on a submenu row and an
// entry, an app without a DBusMenu, an app drawn as a glyph whose icon
// names a FIFO, apps whose tray icons name FIFOs by path and in their
// own icon directory, a WARP-like app whose tray icon is a file named by
// its path (a PNG in a folder the user owns; PNGs that only root can
// change, through tests/runtime.py's stand-in for stat; a symlink, a
// folder, a file over the size limit, a PNG with a FIFO at its @2x name, a
// file swapped for a FIFO while not named, a held check, two apps taking
// turns, checks that time out, are killed, print too much or cannot
// start), WARP's attention icon, a bar built while apps name icon files,
// and no check for an app drawn as a glyph.
ShellRoot {
  id: test
  property int checks: 0
  property int stage: 0
  property int orientation: 0
  property var positions: ["top", "left", "bottom", "right"]
  property var savedProbe: null
  property var savedTray: null
  property real markCenter: 0
  // trayStart() before a widget grows.
  property real trayStartBefore: 0
  // The card's height before it switches menus.
  property real cardHeight: 0
  property int first: 0
  property int second: 1
  property int spotify: -1
  property int plain: -1
  // Of the two apps whose icon files the test names, the one first in the
  // tray (its id), for the check's turns.
  property string turnFirst: ""
  property bool symbolicGrabbed: false
  readonly property string shots: Quickshell.env("FOAMY_TRAY_SHOTS") || ""
  readonly property string theme: Quickshell.env("FOAMY_TRAY_THEME") || "dark"
  readonly property bool flipsTheme: !shots && theme !== "light"

  // Stages run back to back. A stage whose check needs an asynchronous
  // result (the fixture's status poll, a D-Bus round trip, the bar's
  // relayout) gates on it with settle(): when the condition is not true yet,
  // the stage runs again once it is, or fails after `settleMs`. The checks
  // the stage made before it waited run again then, so they are not counted
  // twice. `message` may be a function, so that a failure gives what was
  // measured when the wait ended.
  readonly property int settleMs: 15000
  property bool waiting: false
  // `checks` when the current stage began.
  property int stageChecks: 0
  FoamyWait {
    id: wait
  }
  function settle(condition, message) {
    var text = function () {
      return typeof message === "function" ? message() : message
    }
    if (condition())
      return check(true, text())
    stage--
    checks = stageChecks
    waiting = true
    wait.waitFor(condition, settleMs, function (ok) {
      waiting = false
      if (ok)
        driver.restart()
      else
        check(false, text() + " (not true after " + settleMs + " ms)")
    })
    return false
  }
  // The image:// sources of a menu's visible entry icons, in row order.
  function menuIconSources(menuItem) {
    var sources = [];
    (function walk(item) {
        if (item.sourceSize !== undefined && item.fillMode !== undefined && item.visible && String(item.source).indexOf("image://") === 0)
          sources.push(String(item.source))
        for (var i = 0; i < item.children.length; i++)
          walk(item.children[i])
      })(menuItem)
    return sources
  }
  // The labels of the rows that draw a visible icon `name` (a FoamyIcon),
  // in row order: the label is the Text beside the icon in its row.
  function rowsWithIcon(menuItem, name) {
    var labels = [];
    (function walk(item) {
        if (item.name === name && item.visible) {
          var siblings = item.parent.children
          for (var i = 0; i < siblings.length; i++)
            if (siblings[i].text !== undefined && siblings[i].font !== undefined)
              labels.push(siblings[i].text)
        }
        for (var j = 0; j < item.children.length; j++)
          walk(item.children[j])
      })(menuItem)
    return labels
  }
  // A real mouse click in the middle of the index-th tray icon, through
  // its MouseArea.
  function clickIcon(index, button) {
    var anchor = tray().trayAnchor(index)
    ev.mouseClick(anchor, anchor.width / 2, anchor.height / 2, button, Qt.NoModifier, -1)
  }
  // The visible menu row labelled `label`, or null.
  function menuRow(menuItem, label) {
    var found = null
    function walk(item) {
      if (item.modelData !== undefined && item.stop !== undefined && item.label === label && item.visible)
        found = item
      for (var i = 0; i < item.children.length; i++)
        walk(item.children[i])
    }
    walk(menuItem.flick.contentItem)
    return found
  }
  // A real left click in the middle of a menu row, delivered to whatever the
  // card's window has at that point.
  function clickRow(row) {
    ev.mouseClick(row, row.width / 2, row.height / 2, Qt.LeftButton, Qt.NoModifier, -1)
  }
  // The labels ("back" for the back row) of the menu's rows that draw the
  // keys' cursor (FoamyCursor.byKeys): the cursor with a 1 px accent border.
  function keysBorders(menuItem) {
    var found = [];
    (function walk(item) {
        if (item.borderSpec !== undefined && item.hasCursor !== undefined && item.visible && item.hasCursor && item.byKeys && item.borderTop > 0 && Qt.colorEqual(item.borderSpec.color, item.accent))
          found.push(item.parent.label !== undefined ? item.parent.label : "back")
        for (var i = 0; i < item.children.length; i++)
          walk(item.children[i])
      })(menuItem)
    return found
  }
  function check(ok, message) {
    if (!ok) {
      finished = true
      console.log("FOAMY FAIL " + positions[orientation] + ": " + message)
      Qt.exit(1)
      return false
    }
    checks++
    console.log("PASS: " + positions[orientation] + ": " + message)
    return true
  }
  // trayEntry: the tray's layout entry, e.g. { id: "foamy.tray", glyphs: {...} }
  // for widget settings (default: the plain id).
  function configure(section, hasWidget, hasTray, trayEntry) {
    var layout = {
      left: [],
      center: [],
      right: [],
      tray: []
    }
    if (hasTray !== false)
      layout[section].push(trayEntry || "foamy.tray")
    if (hasWidget)
      layout.tray = [
        {
          id: "test.widget",
          label: "Hosted widget",
          extent: 120
        }
      ]
    bar.barConfig = {
      position: positions[orientation],
      background: "opaque",
      layout: layout
    }
  }
  function tray() {
    return bar.moduleWidgets("foamy.tray")[0]
  }
  function widget() {
    return bar.moduleWidgets("test.widget")[0]
  }
  // The widget in the tray's own section while the menus' layout is set.
  function hosted() {
    return bar.moduleWidgets("test.hosted")[0]
  }
  // Where the tray's slot starts in the bar window.
  function trayStart() {
    return slotFor("foamy.tray").mapToItem(null, 0, 0).x
  }
  function slotFor(id) {
    for (var i = 0; i < bar.moduleSlots.length; i++)
      if (bar.moduleSlots[i].activeItem && bar.moduleSlots[i].activeItem.moduleName === id)
        return bar.moduleSlots[i]
    return null
  }
  // SystemTray doesn't keep registration order: find the apps by id.
  function appIndex(t, id) {
    for (var i = 0; i < t.trayItems.length; i++)
      if (t.trayItems[i].id === id)
        return i
    return -1
  }
  // The visible glyphs (items with text and color) and images in a tray icon.
  function iconParts(anchor) {
    var parts = {
      glyphs: [],
      images: []
    };
    (function walk(item) {
        if (item.visible && item.text !== undefined && item.color !== undefined && item.text !== "")
          parts.glyphs.push(item)
        if (item.visible && item.sourceSize !== undefined && item.fillMode !== undefined)
          parts.images.push(item)
        for (var i = 0; i < item.children.length; i++)
          walk(item.children[i])
      })(anchor)
    return parts
  }
  // The first app's menu is open, with the card and the bar's open-panel
  // mark on its icon.
  function menuOnFirstApp(t) {
    var index = appIndex(t, "foamy-test")
    var anchor = index >= 0 ? t.trayAnchor(index) : null
    return t.trayMenuOpen && !!anchor && t.activeTrayItem === t.trayItems[index] && t.menuPopup.anchorItem === anchor && t.openPanelIndicatorItem === anchor && slotFor("foamy.tray").panelIndicatorItem === anchor
  }
  // How far the open card's middle is from the middle of the icon of app
  // `id` (default the first app), in the bar window's pixels. Meaningful
  // only where the screen edge does not push the card aside.
  function cardOffset(t, id) {
    var anchor = t.trayAnchor(appIndex(t, id || "foamy-test"))
    if (!anchor)
      return Infinity
    var iconMiddle = anchor.mapToItem(null, anchor.width / 2, 0).x
    return Math.abs(t.menuPopup.anchor.rect.x + t.menuPopup.implicitWidth / 2 - iconMiddle)
  }
  // How far the middle of the open-panel mark the bar draws is from the
  // middle of the icon of app `id` (default the first app).
  function markOffset(t, id) {
    var anchor = t.trayAnchor(appIndex(t, id || "foamy-test"))
    var mark = null
    function walk(item) {
      if (item.z === 50 && item.radius !== undefined && item.visible && Qt.colorEqual(item.color, Commons.Color.accent))
        mark = item
      for (var i = 0; i < item.children.length; i++)
        walk(item.children[i])
    }
    walk(slotFor("foamy.tray"))
    if (!anchor || !mark)
      return Infinity
    return Math.abs(mark.mapToItem(null, mark.width / 2, 0).x - anchor.mapToItem(null, anchor.width / 2, 0).x)
  }
  function centredOnFirstApp(t) {
    return cardOffset(t) <= 1 && markOffset(t) <= 1
  }
  function inside(item, ancestor) {
    for (var p = item; p; p = p.parent)
      if (p === ancestor)
        return true
    return false
  }
  function eventLog() {
    events.reload()
    events.waitForJob()
    return events.text()
  }
  // Icon files of the run: the fixture's FIFOs beside the events file, and
  // the WARP-like app's icons in the run's home, in a folder the user owns
  // ("tray-icons/…") or in the one that the stand-in for stat shows as
  // owned by root ("root-icons/…"; tests/runtime.py, status_notifier.py).
  function fifoIcon(name) {
    return Quickshell.env("FOAMY_TRAY_EVENTS").replace(/[^/]*$/, "") + "fifo-icons/" + name
  }
  function homeIcon(relative) {
    return Quickshell.env("HOME") + "/" + relative
  }
  // The status lines of the first `count` apps, all active, and the
  // WARP-like app's line naming its icon file `relative` to the home.
  function activeApps(count, relative) {
    return "Active\n".repeat(count) + "Active " + relative + "\n"
  }
  // The status lines with both apps that name icon files: the WARP-like
  // app's and the WARP app's file, each relative to the home.
  function bothApps(fileRelative, warpRelative) {
    return activeApps(7, fileRelative) + "Active " + warpRelative + "\n"
  }
  // The same by turn: the app first in the tray names `first`.
  function turnApps(first, second) {
    return turnFirst === "foamy-file-icon" ? bothApps(first, second) : bothApps(second, first)
  }
  function turnSecond() {
    return turnFirst === "foamy-file-icon" ? "foamy-warp" : "foamy-file-icon"
  }
  // The Image in a tray icon, also when it is hidden as the source of its
  // recoloured copy (WARP).
  function iconImage(item) {
    if (item.sourceSize !== undefined && item.fillMode !== undefined)
      return item
    for (var i = 0; i < item.children.length; i++) {
      var found = iconImage(item.children[i])
      if (found)
        return found
    }
    return null
  }
  function appImage(t, id) {
    var anchor = t ? t.trayAnchor(appIndex(t, id)) : null
    return anchor ? iconImage(anchor) : null
  }
  // What the tray does with the icon file `relative` of app `id`: the
  // Image's source and status, and the check's answer.
  function fileIconState(t, id, relative) {
    var image = appImage(t, id)
    return image ? "source " + image.source + ", status " + image.status + ", answer " + t.iconFileAnswers[homeIcon(relative)] : "no icon"
  }
  // The icon of app `id` shows its file `relative`.
  function fileIconShows(t, id, relative) {
    var image = appImage(t, id)
    return !!image && image.visible && image.status === Image.Ready && String(image.source) === "image://icon/" + homeIcon(relative)
  }
  // The tray has refused the icon file `relative` of app `id`, and its
  // slot is empty.
  function fileIconRefused(t, id, relative) {
    var image = appImage(t, id)
    return t.iconFileAnswers[homeIcon(relative)] === false && !!image && String(image.source) === ""
  }
  // How many checks of the file `name` the stand-in for stat has held.
  function holds(name) {
    return eventLog().split("\n").filter(function (line) {
      return line === "stat held " + name
    }).length
  }
  // Screenshots (tests/runtime.py --shots): the bar window and the menu card,
  // composed by the script at the card's anchor rect.
  function shot(name) {
    if (!shots)
      return
    var t = tray()
    var barWindow = t.QsWindow.window
    var popup = t.menuPopup
    // The window's own contentItem can't be grabbed; its largest QML child
    // (the bar's loader) spans it.
    var kids = barWindow.contentItem.children
    var surface = null
    for (var i = 0; i < kids.length; i++)
      if (!surface || kids[i].width * kids[i].height > surface.width * surface.height)
        surface = kids[i]
    var at = surface.mapToItem(null, 0, 0)
    surface.grabToImage(function (barImage) {
      var barPath = shots + "/" + name + "-bar.png";
      barImage.saveToFile(barPath)
      var card = popup.cardItem
      if (!t.trayMenuOpen || !card) {
        console.log("FOAMY SHOT " + name + " " + barPath + " - 0 0 " + Math.round(at.x) + " " + Math.round(at.y))
        return
      }
      card.grabToImage(function (cardImage) {
        var cardPath = shots + "/" + name + "-card.png";
        cardImage.saveToFile(cardPath)
        var origin = card.mapToItem(null, 0, 0)
        console.log("FOAMY SHOT " + name + " " + barPath + " " + cardPath + " " + Math.round(popup.anchor.rect.x + origin.x) + " " + Math.round(popup.anchor.rect.y + origin.y) + " " + Math.round(at.x) + " " + Math.round(at.y))
      })
    })
  }

  Component {
    id: trayComponent
    Foamy.Tray {}
  }
  Component {
    id: widgetComponent
    BarWidget {
      id: probe
      // Pixels added to the extent, as a widget whose content changes
      // grows.
      property real grown: 0
      implicitWidth: vertical ? barSize : setting("extent", 120) + grown
      implicitHeight: vertical ? setting("extent", 120) + grown : barSize
      property bool opened: false
      function open() {
        opened = true
      }
      function close() {
        opened = false
      }
      Rectangle {
        anchors.fill: parent
        color: Commons.Color.popups.background
        border.color: Commons.Color.popups.border
        Text {
          anchors.centerIn: parent
          text: probe.setting("label", "Widget")
          rotation: probe.vertical ? 90 : 0
          color: Commons.Color.popups.text
          font.pixelSize: 12
        }
      }
      PopupCard {
        anchorItem: probe
        bar: probe.bar
        owner: probe
        open: probe.opened
        triggerMode: "hover"
        contentWidth: 180
        contentHeight: 60
        Text {
          text: "Hosted panel"
          color: Commons.Color.popups.text
        }
      }
    }
  }
  QtObject {
    id: registry
    property int revision: 0
    property var widgets: ({
        "foamy.tray": {
          component: trayComponent
        },
        "test.widget": {
          component: widgetComponent
        },
        "test.hosted": {
          component: widgetComponent
        }
      })
    function metadataFor(id) {
      return {
        firstParty: false
      }
    }
  }
  Loader {
    id: host
    source: Qt.resolvedUrl("hostbar/Bar.qml")
    onLoaded: {
      item.barWidgetRegistry = registry
      test.configure("right", true)
      driver.start()
    }
  }
  readonly property var bar: host.item
  // The host's tooltip label font (plugins/bar/Bar.qml tooltipLabel).
  TextMetrics {
    id: tooltipMetrics
    font.pixelSize: Style.font.body
  }
  // A menu row's label font (TrayMenu.qml).
  TextMetrics {
    id: labelMetrics
    font.family: FoamyStyle.fontFamily
    font.pixelSize: FoamyStyle.font.body
  }
  FileView {
    id: status
    path: Quickshell.env("FOAMY_TRAY_STATUS")
    // A failed write never reaches the fixture: stop here and name the
    // cause, instead of a later settle that times out and blames the tray.
    onSaveFailed: function (error) {
      test.check(false, "writing the fixture's status file failed: " + FileViewError.toString(error))
    }
  }
  FileView {
    id: events
    path: Quickshell.env("FOAMY_TRAY_EVENTS")
    blockLoading: true
    printErrors: false
  }
  // The names whose held check the stand-in for stat lets go (tests/runtime.py).
  FileView {
    id: statGate
    path: Quickshell.env("FOAMY_TRAY_STAT_GATE")
    onSaveFailed: function (error) {
      test.check(false, "writing the stand-in's gate file failed: " + FileViewError.toString(error))
    }
  }
  readonly property var lightTheme: ({
      "bar.background": "#fafafa",
      "bar.text": "#202020",
      "popups.background": "#fafafa",
      "popups.text": "#202020",
      "popups.border": "#404040"
    })

  TestEvent {
    id: ev
  }

  // One stage per turn of the event loop, so bindings and signals settle in between.
  Timer {
    id: driver
    interval: 1
    onTriggered: test.runStage()
  }
  property bool finished: false
  function runStage() {
    var t = test.tray()
    var m = t ? t.trayMenu : null
    test.stageChecks = test.checks
    switch (test.stage++) {
    case 0:
      test.check(!!t, "real host loads the tray")
      test.check(t.trayItems.length === 0, "private bus starts without active app icons")
      test.check(!!test.widget() && t.visible && t.sectionExtent === 120, "tray section renders with no app icons")
      test.check(test.inside(test.widget(), t.sectionHost), "host draws section widgets inside sectionHost")
      test.check(t.sectionShown && t.sectionShown.width > 0 && t.sectionShown.height > 0, "section exposes visible geometry")
      test.savedProbe = test.widget()
      test.savedTray = t
      test.widget().open()
      break
    case 1:
      test.check(test.widget().opened && bar.traySectionPopoutOpen && t.visible, "hosted popup keeps its visible anchor")
      test.widget().close()
      status.setText("Active\n")
      break
    case 2:
      if (!test.settle(function () {
        return t.trayItems.length === 1 && t.visible
      }, "active application icon joins hosted widget"))
        break
      test.check((t.vertical ? t.implicitHeight : t.implicitWidth) === 120 + t.trayItemExtent, "app and hosted sizes add without overlap")
      test.check(t.sectionHost.x === 0 && t.sectionHost.y === 0, "end-fixed tray keeps app at its fixed edge")
      test.check(slotFor("foamy.tray").hostsTraySection === true, "bar treats the tray as the tray-section host")
      test.configure("left", true)
      break
    case 3:
      test.check(t === test.savedTray && test.widget() === test.savedProbe, "moving tray preserves hosted widget instances")
      test.check(t.sectionEdge === "start", "start-fixed tray forwards its growth edge")
      test.check((t.vertical ? t.sectionHost.y : t.sectionHost.x) === t.trayItemExtent, "start-fixed tray puts section after app icons")
      Commons.Color.shellValues = test.lightTheme
      break
    case 4:
      test.check(t.foreground.r < 0.5, "tray icons follow a light bar's foreground")
      Commons.Color.shellValues = {}
      test.configure("left", false)
      break
    case 5:
      test.check(t.sectionExtent === 0 && t.trayItems.length === 1 && t.visible, "removing hosted widgets leaves app icons")
      status.setText("Passive\n")
      break
    case 6:
      if (!test.settle(function () {
        return !t.visible && t.sectionExtent === 0 && t.sectionShown === null
      }, "empty tray takes no space outside a drag"))
        break
      // Exercise the actual bar's geometry and drop-target code without persisting a move.
      bar.barConfig = {
        position: test.positions[test.orientation],
        background: "opaque",
        layout: {
          left: ["foamy.tray"],
          center: [],
          right: [
            {
              id: "test.widget",
              extent: 80
            }
          ],
          tray: []
        }
      }
      test.stage = 18
      break
    case 7:
      test.check(t.visible && t.sectionExtent >= t.trayItemExtent, "drag exposes empty section drop target")
      var point = t.sectionHost.mapToItem(null, t.sectionHost.width / 2, t.sectionHost.height / 2)
      var target = bar.moduleDropAtScene(point, test.slotFor("test.widget"))
      test.check(target && target.region === "tray", "real bar detects a drop into empty section")
      bar.clearBarDrag()
      test.configure("right", true)
      break
    case 8:
      test.check(t.visible && test.widget(), "hosted widget reappears after drag")
      test.configure("right", true, false)
      break
    case 9:
      test.check(!test.tray() && !test.widget(), "removing tray releases hosted widgets")
      test.configure("right", true)
      break
    case 10:
      test.check(test.tray() && test.widget(), "re-adding tray restores hosted widgets")
      test.savedProbe = null
      test.savedTray = null
      test.nextOrientation()
      break
    case 18:
      bar.beginBarDrag(test.slotFor("test.widget"), 5, 5)
      test.stage = 7
      break

    // --- menus (top bar) ---------------------------------------------------------------
    case 30:
      if (test.theme === "light")
        Commons.Color.shellValues = test.lightTheme
      // Screenshots use Hyprland's common 6 px rounding (foamy doubles it).
      if (test.shots)
        Style.cornerRadius = 6
      status.setText("Active\nActive\n")
      break
    case 31:
      if (!test.settle(function () {
        test.first = test.appIndex(t, "foamy-test")
        test.second = test.appIndex(t, "foamy-second")
        return t.trayItems.length === 2 && test.first >= 0 && test.second >= 0 && !!t.trayItems[test.first].menu
      }, "two apps with menus are shown"))
        break
      test.check(!t.trayMenu, "menu body is not built before the first open")
      test.check(t.trayTooltip(t.trayItems[test.first]) === "Test app", "an app without a tooltip shows its title")
      // The host sizes its tooltip popup to the text: the second app's
      // 20,000-character title would make it about 160,000 px wide.
      var tip = t.trayTooltip(t.trayItems[test.second])
      var tipLines = tip.split("\n")
      var widest = 0
      for (var i = 0; i < tipLines.length; i++) {
        tooltipMetrics.text = tipLines[i]
        widest = Math.max(widest, tooltipMetrics.width)
      }
      test.check(tip.indexOf("<b>Second</b> AAA") === 0 && tipLines.length <= FoamyText.TOOLTIP_LINES && tipLines.every(function (line) {
        return line.length <= FoamyText.TOOLTIP_CHARS
      }) && widest < 1920, "an oversized app tooltip is bounded: " + tipLines.length + " lines, " + tip.length + " chars, " + widest + " px")
      test.check(TrayModel.replacementGlyph({
        id: "steam"
      }) === String.fromCharCode(0xf1b6) && TrayModel.replacementGlyph({
        id: "remmina-icon"
      }) === String.fromCharCode(0xeb3a), "escaped Nerd Font glyphs survive in the QML engine")
      test.clickIcon(test.first, Qt.RightButton)
      break
    case 32:
      if (!test.settle(function () {
        m = t.trayMenu
        // The card's window sizes the body a frame after it opens.
        return t.trayMenuOpen && !!m && m.entries.length === 5 && m.flick.height > 0
      }, "menu opens with the app's DBusMenu entries"))
        break
      test.check(JSON.stringify(m.stops) === "[0,2,4]", "cursor skips the separator and the disabled entry")
      test.check(m.cursor.index === -1, "no row is lit on open")
      test.check(test.keysBorders(m).length === 0, "no keys' border on open: " + test.keysBorders(m))
      // Menu text is the kit menu's size (FoamyMenu: body), in logical
      // pixels, so it follows the font scale and the monitor's scaling.
      var sizes = [];
      (function walk(item) {
          if (item.text !== undefined && item.font !== undefined && item.text === "Stations")
            sizes.push(item.font.pixelSize)
          for (var i = 0; i < item.children.length; i++)
            walk(item.children[i])
        })(m)
      test.check(sizes.length === 1 && sizes[0] === FoamyStyle.font.body, "menu text is the kit menu's size: " + sizes)
      var labels = [];
      (function walk(item) {
          if (item.lineCount !== undefined && String(item.text).indexOf("Offline mode") === 0)
            labels.push(item)
          for (var i = 0; i < item.children.length; i++)
            walk(item.children[i])
        })(m)
      test.check(labels.length === 1 && labels[0].lineCount === 1 && labels[0].height <= FoamyStyle.controlHeight && labels[0].text === "Offline mode second line third line", "a multi-line app label stays on its row: " + labels.map(function (l) {
        return l.lineCount + " lines, " + l.height + " px"
      }))
      // The app's menu icons name FIFOs by path and through its
      // IconThemePath; opening either blocks the shell, so the menu opening
      // at all is the main check. Only a name the icon theme has keeps its
      // icon, without the app's path. tests/runtime.py installs
      // foamy-theme-icon, but offscreen Qt has no icon search paths, so
      // there the theme finds nothing and no entry keeps an icon.
      var icons = test.menuIconSources(m)
      var themed = Quickshell.hasThemeIcon("foamy-theme-icon") ? ["image://icon/foamy-theme-icon"] : []
      test.check(JSON.stringify(icons) === JSON.stringify(themed), "menu icons keep names the icon theme has: [" + icons + "]")
      test.check(t.openPanelIndicatorItem === t.trayAnchor(test.first), "open-panel mark targets the clicked icon")
      var slot = test.slotFor("foamy.tray")
      test.check(slot.panelIndicatorItem === t.trayAnchor(test.first), "the bar reads openPanelIndicatorItem")
      test.markCenter = slot.panelIndicatorCenter
      var parents = test.rowsWithIcon(m, "chevron-right")
      test.check(JSON.stringify(parents) === JSON.stringify(["Stations"]), "only the entry with a submenu shows a chevron: " + JSON.stringify(parents))
      // A card that measures the bar wrongly caps every menu at about 120 px,
      // and then even this four-row menu scrolls.
      test.check(m.flick.contentHeight <= m.flick.height + 0.5 && !m.flick.interactive, "a short menu shows every row without scrolling: " + m.flick.contentHeight + " in " + m.flick.height + " px")
      test.shot("menu")
      // The menu body is first built here, in the dark theme: switch the
      // open menu to a light one (screenshots keep their theme).
      if (test.flipsTheme)
        Commons.Color.shellValues = test.lightTheme
      break
    case 33:
      if (test.flipsTheme) {
        var stations = [];
        (function walk(item) {
            if (item.text === "Stations" && item.color !== undefined)
              stations.push(item)
            for (var i = 0; i < item.children.length; i++)
              walk(item.children[i])
          })(m)
        test.check(stations.length === 1 && stations[0].color.r < 0.5, "menu text follows a light theme: " + stations.map(function (s) {
          return s.color
        }))
        Commons.Color.shellValues = {}
      }
      m.moveRequested(0, 1)
      m.moveRequested(0, 1)
      test.check(m.cursor.index === 1 && m.entryAt(m.cursor.index).text === "Stations", "Down moves the single cursor")
      test.shot("menu-cursor")
      break
    case 34:
      m.moveRequested(1, 0)
      break
    case 35:
      // The submenu's entries come from the app over D-Bus.
      if (!test.settle(function () {
        return t.submenuDepth === 1 && m.title === "Stations" && m.entries.length === 2
      }, "Right opens the submenu"))
        break
      test.check(m.cursor.index === 1, "a submenu opened from the keyboard lights its first entry")
      var checked = test.rowsWithIcon(m, "check")
      test.check(JSON.stringify(checked) === JSON.stringify(["Radio B"]), "only the checked radio entry shows a check mark: " + JSON.stringify(checked))
      test.shot("submenu")
      break
    // A keyboard level change lights the new level's first row one turn
    // later (keyboardLevelChange drops then); wait for it before the next key.
    case 36:
      m.moveRequested(-1, 0)
      test.check(t.submenuDepth === 0 && t.trayMenuOpen, "Left goes back one level")
      break
    case 37:
      if (!test.settle(function () {
        return m.cursor.index === 0 && !m.keyboardLevelChange
      }, "a level reached from the keyboard lights its first entry"))
        break
      test.check(JSON.stringify(test.keysBorders(m)) === JSON.stringify(["Open window"]), "the row a keyboard level change lights shows the keys' border: " + test.keysBorders(m))
      m.moveRequested(0, 1)
      test.check(m.entryAt(m.cursor.index).text === "Stations", "Down reaches the submenu row")
      test.check(JSON.stringify(test.keysBorders(m)) === JSON.stringify(["Stations"]), "Down: the keys' border on the cursor's row only: " + test.keysBorders(m))
      // The pointer onto another row: the cursor there, no keys' border.
      var quit = test.menuRow(m, "Quit")
      ev.mouseMove(quit, quit.width / 2, quit.height / 2, -1, Qt.NoButton, Qt.NoModifier)
      test.check(m.cursor.index === m.stopFor(quit.index) && test.keysBorders(m).length === 0, "the pointer on Quit: the cursor there, no keys' border: " + m.cursor.index + " " + test.keysBorders(m))
      // The keys back on Quit under the resting pointer; a move inside it takes the cursor back.
      m.moveRequested(0, -1)
      m.moveRequested(0, 1)
      test.check(JSON.stringify(test.keysBorders(m)) === JSON.stringify(["Quit"]), "the keys back on the row under the pointer: their border: " + test.keysBorders(m))
      ev.mouseMove(quit, quit.width / 2 + 3, quit.height / 2, -1, Qt.NoButton, Qt.NoModifier)
      test.check(m.cursor.index === m.stopFor(quit.index) && test.keysBorders(m).length === 0, "a pointer move inside Quit: no keys' border: " + test.keysBorders(m))
      // The pointer's cursor on Stations, then the pointer off the menu: Enter
      // opens the submenu from the keys (see case 38).
      var stationsRow = test.menuRow(m, "Stations")
      ev.mouseMove(stationsRow, stationsRow.width / 2, stationsRow.height / 2, -1, Qt.NoButton, Qt.NoModifier)
      ev.mouseMove(m, m.width / 2, -4, -1, Qt.NoButton, Qt.NoModifier)
      test.check(m.entryAt(m.cursor.index).text === "Stations" && !m.cursor.byKeys, "the pointer left the cursor on Stations")
      m.activateRequested()
      break
    case 38:
      if (!test.settle(function () {
        return t.submenuDepth === 1 && m.entries.length === 2 && m.cursor.index === 1 && !m.keyboardLevelChange
      }, "Enter on a submenu row opens it"))
        break
      // Enter on the pointer's row: the submenu's first entry is the keys'.
      test.check(JSON.stringify(test.keysBorders(m)) === JSON.stringify(["Radio A"]), "a submenu opened with Enter shows the keys' border on its first entry: " + test.keysBorders(m))
      m.moveRequested(0, -1)
      test.check(m.cursor.index === 0, "Up reaches the back row")
      test.check(JSON.stringify(test.keysBorders(m)) === JSON.stringify(["back"]), "Up: the keys' border on the back row: " + test.keysBorders(m))
      m.activateRequested()
      test.check(t.submenuDepth === 0 && t.trayMenuOpen, "Enter on the back row goes back")
      break
    case 39:
      if (!test.settle(function () {
        return m.cursor.index === 0 && !m.keyboardLevelChange
      }, "the root is lit at its first entry again"))
        break
      m.moveRequested(0, 1)
      m.moveRequested(1, 0)
      break
    case 40:
      if (!test.settle(function () {
        return t.submenuDepth === 1 && m.entries.length === 2 && !m.keyboardLevelChange
      }, "Right opens the submenu again"))
        break
      m.closeRequested()
      test.check(t.submenuDepth === 0 && t.trayMenuOpen, "Esc in a submenu goes back one level")
      m.tabRequested(1)
      break
    case 41:
      if (!test.settle(function () {
        return m.entries.length === 41 && m.entries[0].text === "<b>Second</b> action" && m.cursor.index === -1
      }, "the next menu starts at its top, unlit"))
        break
      test.check(t.activeTrayItem === t.trayItems[test.second] && t.openPanelIndicatorItem === t.trayAnchor(test.second), "Tab opens the next app's menu")
      var dataIcons = test.menuIconSources(m)
      test.check(dataIcons.length === 1 && dataIcons[0].indexOf("image://qsimage/") === 0, "an in-memory menu icon (icon-data) is shown: " + dataIcons)
      test.check(Math.abs(Math.abs(test.slotFor("foamy.tray").panelIndicatorCenter - test.markCenter) - t.trayItemExtent) < 1, "the mark moves under the icon whose menu is open")
      // An app's label is plain text: drawn as rich text, the tags would
      // vanish and the row would be narrower.
      var marked = [];
      (function walk(item) {
          if (item.contentWidth !== undefined && String(item.text).indexOf("<b>Second</b>") === 0)
            marked.push(item)
          for (var i = 0; i < item.children.length; i++)
            walk(item.children[i])
        })(m)
      labelMetrics.text = "<b>Second</b> action"
      test.check(marked.length === 1 && marked[0].contentWidth >= labelMetrics.width - 1, "a menu label with markup is drawn as plain text: " + marked.map(function (l) {
        return l.contentWidth + " of " + labelMetrics.width + " px"
      }))
      var capped = [];
      (function walk(item) {
          if (item.contentWidth !== undefined && String(item.text).indexOf("Item 40") === 0)
            capped.push(item.text)
          for (var i = 0; i < item.children.length; i++)
            walk(item.children[i])
        })(m)
      test.check(capped.length === 1 && capped[0].length === TrayModel.MENU_LABEL_MAX && capped[0].indexOf("Item 40 ZZZ") === 0 && capped[0].slice(-1) === "…", "an oversized menu label with control characters is bounded before QQuickText shapes it: " + JSON.stringify(capped.map(function (l) {
        return l.length + ":" + l.slice(0, 12) + "…" + l.slice(-2)
      })))
      test.shot("tab")
      break
    case 42:
      // Every row of this menu is a plain entry, so row n starts at
      // n * controlHeight. Check after every key: at the end of the menu,
      // revealing the row and jumping to the bottom look the same.
      var rowHeight = FoamyStyle.controlHeight
      var hiddenRow = -1
      var cursorInView = function () {
        var top = m.cursor.index * rowHeight
        return top >= m.flick.contentY && top + rowHeight <= m.flick.contentY + m.flick.height + 0.5
      }
      for (var n = 0; n < 41 && hiddenRow < 0; n++) {
        m.moveRequested(0, 1)
        if (!cursorInView())
          hiddenRow = m.cursor.index
      }
      test.check(hiddenRow < 0, "Down keeps the lit row in view: row " + hiddenRow + " at contentY " + m.flick.contentY)
      test.check(m.cursor.index === 40 && m.flick.interactive && m.flick.contentY > 0 && m.flick.contentY + m.flick.height >= m.flick.contentHeight - 1, "the keyboard cursor's row is scrolled into view in a long menu: " + m.flick.contentY + " of " + m.flick.contentHeight + " px")
      for (n = 0; n < 40 && hiddenRow < 0; n++) {
        m.moveRequested(0, -1)
        if (!cursorInView())
          hiddenRow = m.cursor.index
      }
      test.check(hiddenRow < 0 && m.cursor.index === 0 && m.flick.contentY === 0, "Up keeps the lit row in view back to the top: row " + (hiddenRow < 0 ? m.cursor.index : hiddenRow) + " at contentY " + m.flick.contentY)
      // Close it scrolled down and lit, for the reopen check below.
      for (n = 0; n < 40; n++)
        m.moveRequested(0, 1)
      test.check(m.cursor.index === 40 && m.flick.contentY > 0, "the long menu is scrolled before it closes: " + m.flick.contentY)
      t.menuPopup.close()
      break
    case 43:
      if (!test.settle(function () {
        return !t.menuPopup.visible
      }, "the scrolled menu closes"))
        break
      t.openTrayMenu(t.trayItems[test.second], t.trayAnchor(test.second))
      break
    case 44:
      if (!test.settle(function () {
        return t.trayMenuOpen && m.entries.length === 41
      }, "the long menu opens again"))
        break
      test.check(m.flick.contentY === 0 && m.cursor.index === -1, "a menu closed while scrolled reopens at its top, unlit: " + m.flick.contentY)
      break
    case 45:
      m.tabRequested(-1)
      test.check(t.activeTrayItem === t.trayItems[test.first], "Shift-Tab goes back to the previous app's menu")
      break
    case 46:
      // The first app's entries load again over D-Bus after the switch.
      if (!test.settle(function () {
        return m.entries.length === 5 && m.entryAt(0).text === "Open window"
      }, "Shift-Tab shows the previous app's entries again"))
        break
      m.moveRequested(0, 1)
      m.activateRequested()
      break
    case 47:
      test.check(!t.trayMenuOpen, "activating an entry closes the menu")
      break
    case 48:
      if (!test.settle(function () {
        return test.eventLog().indexOf("/org/foamy/One 1 clicked") !== -1
      }, "Enter sends the entry's click to the app"))
        break
      t.openTrayMenu(t.trayItems[test.first], t.trayAnchor(test.first))
      test.stage = 70
      break
    case 70:
      // The tray ignores row clicks for a beat after a level change.
      if (!test.settle(function () {
        return t.trayMenuOpen && m.entries.length === 5 && m.flick.height > 0 && !t.menuLevelSettling && !!test.menuRow(m, "Stations")
      }, "the first app's menu opens for the pointer"))
        break
      // Enter with no row lit changes nothing; the click's level is the pointer's (case 71).
      m.activateRequested()
      test.clickRow(test.menuRow(m, "Stations"))
      break
    case 71:
      if (!test.settle(function () {
        return t.submenuDepth === 1 && m.entries.length === 2
      }, "a click on a submenu row opens it"))
        break
      test.check(test.keysBorders(m).length === 0, "a submenu the pointer opened, after Enter with no row lit: no keys' border: " + test.keysBorders(m))
      m.closeRequested()
      break
    case 72:
      if (!test.settle(function () {
        return t.submenuDepth === 0 && m.entries.length === 5 && !t.menuLevelSettling && !!test.menuRow(m, "Quit")
      }, "the root level is back for the pointer"))
        break
      test.clickRow(test.menuRow(m, "Quit"))
      break
    case 73:
      test.check(!t.trayMenuOpen, "a click on an entry closes the menu")
      break
    case 74:
      if (!test.settle(function () {
        return test.eventLog().indexOf("/org/foamy/One 5 clicked") !== -1
      }, "a click on an entry sends its click to the app"))
        break
      t.openTrayMenu(t.trayItems[test.first], t.trayAnchor(test.first))
      test.stage = 49
      break
    case 49:
      if (!test.settle(function () {
        return t.trayMenuOpen && m.entries.length === 5
      }, "the first app's menu opens again"))
        break
      m.moveRequested(0, 1)
      m.moveRequested(0, 1)
      m.moveRequested(1, 0)
      break
    case 50:
      // Close only once the card has faded in: a card closed before its
      // first frame is hidden at once and never fades.
      if (!test.settle(function () {
        return t.submenuDepth === 1 && m.entries.length === 2 && !!t.menuPopup.cardItem && t.menuPopup.cardItem.opacity >= 1
      }, "a submenu is open in a shown card"))
        break
      // What the host's card runs on an outside click.
      t.menuPopup.close()
      test.check(!t.trayMenuOpen && t.submenuDepth === 1 && t.menuPopup.visible, "the host's close() closes the tray menu; the submenu stays during the fade")
      break
    case 51:
      if (!test.settle(function () {
        return !t.menuPopup.visible && t.submenuDepth === 0 && m.cursor.index === -1
      }, "a closed menu resets when its fade ends"))
        break
      test.check(t.activeTrayItem === null && t.activeTrayAnchor === null && t.activeTrayAnchorPlace === "" && m.entries.length === 0, "a closed menu releases its active item, anchor and opener")
      t.openTrayMenu(t.trayItems[test.first], t.trayAnchor(test.first))
      break
    case 52:
      if (!test.settle(function () {
        return t.trayMenuOpen && m.entries.length === 5
      }, "reopening loads the app's entries again"))
        break
      test.check(t.submenuDepth === 0 && m.cursor.index === -1, "reopening starts unlit at the top")
      m.closeRequested()
      break
    case 53:
      test.check(!t.trayMenuOpen, "Esc at the top level closes the menu")
      // Omarchy's default place: first in the right section, with widgets
      // after it. The tray grows and shrinks at its left edge there, so an
      // app joining or leaving moves the other icons, and the screen edge
      // does not hold the card in place. A widget in the tray's own section
      // sits before the icons.
      bar.barConfig = {
        position: "top",
        background: "opaque",
        layout: {
          left: [],
          center: [],
          right: ["foamy.tray",
            {
              id: "test.widget",
              label: "Right of the tray",
              extent: 200
            }
          ],
          tray: [
            {
              id: "test.hosted",
              label: "In the tray",
              extent: 40
            }
          ]
        }
      }
      test.stage = 90
      break
    case 90:
      if (!test.settle(function () {
        // Stage 54 checks a new open: the card closed above has faded out.
        var neighbour = test.widget()
        return !t.menuPopup.visible && !!neighbour && neighbour.width === 200 && neighbour.mapToItem(null, 0, 0).x >= t.mapToItem(null, t.width, 0).x && !!test.hosted() && test.hosted().width === 40
      }, "the tray moves in front of another widget"))
        break
      t.openTrayMenu(t.trayItems[test.first], t.trayAnchor(test.first))
      test.stage = 54
      break
    case 54:
      test.check(t.trayMenuOpen && t.activeTrayItem === t.trayItems[test.first], "the first app's menu is open again")
      if (!test.settle(function () {
        return test.centredOnFirstApp(t)
      }, function () {
        return "the card and the bar's mark open centred on the icon: card " + test.cardOffset(t) + " px, mark " + test.markOffset(t) + " px off"
      }))
        break
      // Another app joins while the menu is open.
      status.setText("Active\nActive\nActive\n")
      break
    case 55:
      if (!test.settle(function () {
        return t.trayItems.length === 3
      }, "a third app joins the tray"))
        break
      test.check(test.menuOnFirstApp(t), "another app joining keeps the menu open")
      if (!test.settle(function () {
        return test.centredOnFirstApp(t)
      }, function () {
        return "the card and the bar's mark move with the icon when another app joins: card " + test.cardOffset(t) + " px, mark " + test.markOffset(t) + " px off"
      }))
        break
      // Another app leaves.
      status.setText("Active\nPassive\nActive\n")
      break
    case 56:
      if (!test.settle(function () {
        return t.trayItems.length === 2
      }, "an app leaves the tray"))
        break
      test.check(test.menuOnFirstApp(t), "another app leaving keeps the menu open")
      if (!test.settle(function () {
        return test.centredOnFirstApp(t)
      }, function () {
        return "the card and the bar's mark move with the icon when another app leaves: card " + test.cardOffset(t) + " px, mark " + test.markOffset(t) + " px off"
      }))
        break
      // The widget beside the tray grows, as its content changes: the bar
      // moves the whole tray to the left.
      test.trayStartBefore = test.trayStart()
      test.widget().grown = 40
      test.stage = 91
      break
    case 91:
      if (!test.settle(function () {
        return Math.abs(test.trayStart() - test.trayStartBefore + 40) < 1 && test.centredOnFirstApp(t)
      }, function () {
        return "the card and the bar's mark follow the icon when a widget beside the tray grows: tray moved " + (test.trayStart() - test.trayStartBefore) + " px, card " + test.cardOffset(t) + " px, mark " + test.markOffset(t) + " px off"
      }))
        break
      // The widget in the tray's section grows: the tray grows to the left
      // and its icons move right inside it, so the icon stays on the screen
      // but moves in the tray's slot, where the bar draws the mark.
      test.trayStartBefore = test.trayStart()
      test.hosted().grown = 30
      break
    case 92:
      if (!test.settle(function () {
        return Math.abs(test.trayStart() - test.trayStartBefore + 30) < 1 && test.centredOnFirstApp(t)
      }, function () {
        return "the card and the bar's mark follow the icon when a widget in the tray grows: tray moved " + (test.trayStart() - test.trayStartBefore) + " px, card " + test.cardOffset(t) + " px, mark " + test.markOffset(t) + " px off"
      }))
        break
      // The menu closes with two icons in the tray. The bar fades its mark
      // out as the card fades: the next frames still draw it.
      var markSlot = test.slotFor("foamy.tray")
      var markWidth = markSlot.panelIndicatorExtent
      t.menuPopup.close()
      test.check(!t.trayMenuOpen && t.menuPopup.visible && test.markOffset(t) <= 1 && markSlot.panelIndicatorExtent === markWidth, "the bar's mark fades out under the icon: " + test.markOffset(t) + " px off, " + markSlot.panelIndicatorExtent + " of " + markWidth + " px wide")
      break
    case 93:
      if (!test.settle(function () {
        return !t.menuPopup.visible
      }, "the closed card fades out"))
        break
      // A Steam-like app joins, with a menu of the shape of Spotify's.
      status.setText("Active\nPassive\nActive\n\nActive\n")
      break
    case 94:
      if (!test.settle(function () {
        var steam = test.appIndex(t, "steam")
        return steam >= 0 && !!t.trayAnchor(steam) && !!t.trayItems[steam].menu
      }, "a Steam-like app with a menu joins"))
        break
      t.openTrayMenu(t.trayItems[test.appIndex(t, "steam")], t.trayAnchor(test.appIndex(t, "steam")))
      break
    case 95:
      // A card closed before it has faded in is hidden at once.
      if (!test.settle(function () {
        return t.trayMenuOpen && !!m && m.entries.length === 3 && !!t.menuPopup.cardItem && t.menuPopup.cardItem.opacity >= 1 && test.cardOffset(t, "steam") <= 1
      }, "the Steam-like app's menu is open in a shown card"))
        break
      test.cardHeight = t.menuPopup.implicitHeight
      t.menuPopup.close()
      // Spotify's menu opens before the card has faded out. That menu is
      // loaded already (a left-click needs it) and as tall as Steam's, so
      // the card neither shows anew nor changes size: only the tray can
      // anchor it to its new icon.
      var spotify = test.appIndex(t, "spotify-client")
      t.openTrayMenu(t.trayItems[spotify], t.trayAnchor(spotify))
      break
    case 96:
      if (!test.settle(function () {
        return t.trayMenuOpen && test.cardOffset(t, "spotify-client") <= 1 && test.markOffset(t, "spotify-client") <= 1
      }, function () {
        return "a menu opened on another icon as the card fades out moves there: card " + test.cardOffset(t, "spotify-client") + " px, mark " + test.markOffset(t, "spotify-client") + " px off"
      }))
        break
      test.check(t.menuPopup.implicitHeight === test.cardHeight, "the card kept its size as it switched menus: " + t.menuPopup.implicitHeight + " of " + test.cardHeight + " px")
      test.widget().grown = 0
      test.hosted().grown = 0
      // The Steam-like app leaves while a menu is open, so that no icon is
      // rebuilt below while the closed card fades out (see stage 57).
      status.setText("Active\nPassive\nActive\n")
      break
    case 97:
      if (!test.settle(function () {
        return t.trayItems.length === 2 && t.trayMenuOpen
      }, "the Steam-like app leaves"))
        break
      t.openTrayMenu(t.trayItems[test.appIndex(t, "foamy-test")], t.trayAnchor(test.appIndex(t, "foamy-test")))
      // The app turns passive (or quits) while its menu is open.
      status.setText("Passive\nPassive\nActive\n")
      test.stage = 57
      break
    case 57:
      // Apps come back below only once the closed card is gone. Offscreen,
      // Quickshell re-anchors a card whose icon is rebuilt by hiding and
      // showing it, and in the last frame of its fade-out that leaves the
      // card shown.
      if (!test.settle(function () {
        return t.trayItems.length === 1 && !t.trayMenuOpen && !t.menuPopup.visible
      }, "a menu closes when its app's icon goes away"))
        break
      test.configure("right", true)
      status.setText("Active\nActive\nActive\n")
      break
    case 58:
      test.settle(function () {
        // The fixture polls each app on its own: wait until all three are
        // back, or a later one joining moves Spotify to another index.
        test.spotify = test.appIndex(t, "spotify-client")
        return t.trayItems.length === 3 && test.spotify >= 0 && !!t.trayAnchor(test.spotify)
      }, "a Spotify-like app hidden to the tray is shown")
      break
    case 59:
      // Its menu loads over D-Bus after the icon shows; a click before that
      // falls back to Activate.
      if (!test.settle(function () {
        var anchor = t.trayAnchor(test.spotify)
        return TrayModel.showWindowEntry(anchor.windowApp, anchor.windowAppEntries) >= 0
      }, "its Show Spotify entry is loaded"))
        break
      // No Hyprland window offscreen, so the click goes to its "Show Spotify" entry.
      t.trayAnchor(test.spotify).primaryClick()
      break
    case 60:
      if (!test.settle(function () {
        return test.eventLog().indexOf("/org/foamy/Spotify 3 clicked") !== -1
      }, "left-click on Spotify triggers Show Spotify"))
        break
      test.check(test.eventLog().indexOf("/org/foamy/Spotify - activate") === -1 && !t.trayMenuOpen, "and neither sends Activate nor opens the menu")
      // The Spotify click came later on the same D-Bus connection, so a second
      // click from the earlier Enter would be in the log by now.
      var firstClicks = test.eventLog().split("\n").filter(function (line) {
        return line === "/org/foamy/One 1 clicked"
      })
      test.check(firstClicks.length === 1, "Enter sent exactly one click: " + firstClicks.length)
      status.setText("Active\nActive\nActive\nActive\n")
      break
    case 61:
      if (!test.settle(function () {
        test.plain = test.appIndex(t, "foamy-plain")
        return t.trayItems.length === 4 && test.plain >= 0 && !!t.trayAnchor(test.plain)
      }, "an app without a DBusMenu is shown"))
        break
      test.check(!t.trayItems[test.plain].hasMenu && !t.trayItems[test.plain].menu, "and Quickshell reports no menu for it")
      // Hover the second app, whose title is 20,000 characters long: the
      // host sizes its tooltip to the text the hover hands it. Only one
      // hover per run: once the host's tooltip popup is up, the offscreen
      // run delivers no further hover to the bar. And only once the bar is
      // still: a closed menu's card that hides after the hover takes the
      // hover from the bar, and after an app joins the bar lays the tray
      // out in steps, its slot first and then the section around it, which
      // moves the icon from under the pointer.
      if (!test.settle(function () {
        var slot = test.slotFor("foamy.tray")
        return !t.menuPopup.visible && Math.abs(slot.width - slot.implicitWidth) < 0.5 && slot.x + slot.width <= slot.parent.width + 0.5
      }, "the bar is still before an icon is hovered"))
        break
      var secondIcon = t.trayAnchor(test.appIndex(t, "foamy-second"))
      ev.mouseMove(secondIcon, secondIcon.width / 2, secondIcon.height / 2, -1, Qt.NoButton, Qt.NoModifier)
      break
    case 62:
      // The host shows a tooltip only while the icon reports the hover.
      if (!test.settle(function () {
        return bar.tooltipShown && bar.tooltipTarget === t.trayAnchor(test.appIndex(t, "foamy-second"))
      }, "hovering an icon shows its tooltip through the host"))
        break
      var hoverLines = bar.tooltipText.split("\n")
      test.check(bar.tooltipText.indexOf("<b>Second</b> AAA") === 0 && hoverLines.length <= FoamyText.TOOLTIP_LINES && hoverLines.every(function (line) {
        return line.length <= FoamyText.TOOLTIP_CHARS
      }), "a hovered app's oversized tooltip reaches the host bounded: " + hoverLines.length + " lines, " + bar.tooltipText.length + " chars")
      var hoveredSecond = t.trayAnchor(test.appIndex(t, "foamy-second"))
      test.clickIcon(test.appIndex(t, "foamy-second"), Qt.RightButton)
      test.check(t.trayMenuOpen && !bar.tooltipShown && bar.tooltipTarget === null, "opening an icon's menu hides its tooltip")
      test.check(!hoveredSecond.tooltipHovered, "an icon suppresses tooltipHovered while its menu is open")
      bar.showTooltip(hoveredSecond, t.trayTooltip(t.trayItems[test.appIndex(t, "foamy-second")]))
      test.check(!bar.tooltipShown && bar.tooltipTarget === null && bar.pendingTooltipTarget === null, "hovering an icon whose menu is open schedules no tooltip")
      t.close()
      test.check(!t.trayMenuOpen && hoveredSecond.tooltipHovered, "closing the menu restores tooltipHovered while the pointer stays on the icon")
      test.stage = 150
      break
    case 150:
      if (!test.settle(function () {
        return !t.menuPopup.visible
      }, "the menu opened over the hovered icon closes"))
        break
      test.clickIcon(test.plain, Qt.RightButton)
      test.check(!t.trayMenuOpen && !t.menuPopup.open, "right-click on it opens no menu card")
      test.clickIcon(test.plain, Qt.LeftButton)
      test.clickIcon(test.plain, Qt.MiddleButton)
      test.stage = 63
      break
    case 63:
      // D-Bus keeps one connection's calls in order: once the middle-click's
      // call is in, any call of the clicks before it is too.
      if (!test.settle(function () {
        return test.eventLog().indexOf("/org/foamy/Plain - secondary-activate") !== -1
      }, "a middle-click on it reaches the app"))
        break
      var plainLog = test.eventLog().split("\n").filter(function (line) {
        return line.indexOf("/org/foamy/Plain ") === 0
      })
      test.check(JSON.stringify(plainLog) === JSON.stringify(["/org/foamy/Plain - activate", "/org/foamy/Plain - secondary-activate"]), "left-click activates, middle-click secondary-activates, right-click calls nothing: " + JSON.stringify(plainLog))
      // A light bar: its foreground (bar.text) is dark while the shell's
      // global foreground stays light, so a glyph that ignores the bar's
      // colour is seen.
      Commons.Color.shellValues = test.lightTheme
      // The glyphs setting from the host's layout entry, as in shell.json.
      test.configure("right", true, true, {
        id: "foamy.tray",
        glyphs: {
          "foamy-test": "\u{f1bc}"
        }
      })
      break
    case 64:
      if (!test.settle(function () {
        var parts = test.iconParts(t.trayAnchor(test.appIndex(t, "foamy-test")))
        return parts.glyphs.length > 0 && parts.glyphs[0].text === "\u{f1bc}"
      }, "the glyphs setting replaces the app's icon"))
        break
      var parts = test.iconParts(t.trayAnchor(test.appIndex(t, "foamy-test")))
      test.check(parts.glyphs.every(function (g) {
        return Qt.colorEqual(g.color, t.foreground)
      }) && t.foreground.r < 0.5 && parts.images.length === 0, "the glyph takes the light bar's foreground and hides the icon: " + parts.glyphs.length + " glyphs, " + parts.images.length + " images, " + parts.glyphs.map(function (g) {
        return g.color
      }))
      test.clickIcon(test.appIndex(t, "foamy-test"), Qt.LeftButton)
      break
    case 65:
      if (!test.settle(function () {
        return test.eventLog().indexOf("/org/foamy/One - activate") !== -1
      }, "left-click on an app with a glyph still activates it"))
        break
      test.check(!t.trayMenuOpen, "a glyph changes only the icon, not the click")
      test.configure("right", true, true, {
        id: "foamy.tray",
        glyphs: ["x"]
      })
      break
    case 66:
      if (!test.settle(function () {
        var parts = test.iconParts(t.trayAnchor(test.appIndex(t, "foamy-test")))
        return parts.glyphs.length === 0 && parts.images.length === 1
      }, "a malformed glyphs setting keeps the app's icon"))
        break
      Commons.Color.shellValues = {}
      test.configure("right", true)
      // A Steam-like app joins: the tray draws it as a glyph, and its icon
      // names a FIFO.
      status.setText("Active\nActive\nActive\nActive\nActive\n")
      break
    case 67:
      if (!test.settle(function () {
        var anchor = t.trayAnchor(test.appIndex(t, "steam"))
        var parts = anchor ? test.iconParts(anchor) : null
        return !!parts && parts.glyphs.length > 0 && parts.glyphs[0].text === "\u{f1b6}"
      }, "a Steam-like app is drawn as a glyph"))
        break
      // An Image loads its source as the icon is made, and the fixture logs
      // an open of the file before the shell can go on.
      test.check(test.eventLog().indexOf("/org/foamy/Steam - icon opened") === -1, "an app drawn as a glyph does not open the icon file it names")
      // Two apps join whose tray icons are FIFOs: one names it by its path,
      // one by a name that only its own icon directory has.
      status.setText("Active\nActive\nActive\nActive\nActive\nActive\nActive\n")
      break
    case 68:
      // The tray checks a file named by its path before it opens it: wait
      // for its answer, so that an open after it would be logged too.
      if (!test.settle(function () {
        return !!t.trayAnchor(test.appIndex(t, "foamy-path-icon")) && !!t.trayAnchor(test.appIndex(t, "foamy-dir-icon")) && t.iconFileAnswers[test.fifoIcon("path-icon.png")] !== undefined
      }, "two apps whose tray icons name files join the tray, and the tray has checked the file named by its path"))
        break
      test.check(test.eventLog().indexOf("stat ran path-icon.png") !== -1, "the stand-in for stat checked the file named by its path")
      // As above, an open would be logged before the shell went on.
      var opened = ["/org/foamy/PathIcon", "/org/foamy/DirIcon"].filter(function (app) {
        return test.eventLog().indexOf(app + " - icon opened") !== -1
      })
      test.check(opened.length === 0, "a tray icon that names a file, by its path or in the app's icon directory, is not opened: " + JSON.stringify(opened))
      var drawn = test.iconParts(t.trayAnchor(test.appIndex(t, "foamy-test"))).images
      test.check(drawn.length === 1 && drawn[0].status === Image.Ready, "an app's in-memory tray icon is still drawn: " + drawn.map(function (image) {
        return image.source + " status " + image.status
      }))
      // A WARP-like app joins: its tray icon is only the path of a PNG in a
      // folder the user owns.
      status.setText(test.activeApps(7, "tray-icons/disconnected.png"))
      test.stage = 100
      break
    case 100:
      if (!test.settle(function () {
        return test.fileIconRefused(t, "foamy-file-icon", "tray-icons/disconnected.png")
      }, function () {
        return "a regular PNG in a folder the user owns stays empty: " + test.fileIconState(t, "foamy-file-icon", "tray-icons/disconnected.png")
      }))
        break
      test.check(test.eventLog().indexOf("stat ran disconnected.png") !== -1, "the stand-in for stat checked the user-owned PNG")
      // The app names a PNG that only root can change, as WARP's are.
      status.setText(test.activeApps(7, "root-icons/disconnected.png"))
      break
    case 101:
      if (!test.settle(function () {
        return test.fileIconShows(t, "foamy-file-icon", "root-icons/disconnected.png")
      }, function () {
        return "the icon follows the app to a regular PNG that only root can change, and draws it: " + test.fileIconState(t, "foamy-file-icon", "root-icons/disconnected.png")
      }))
        break
      status.setText(test.activeApps(7, "root-icons/foamy-symbolic"))
      test.stage = 151
      break
    case 151:
      if (!test.settle(function () {
        return test.fileIconShows(t, "foamy-file-icon", "root-icons/foamy-symbolic")
      }, function () {
        return "a -symbolic tray icon stays visible under the software renderer: " + test.fileIconState(t, "foamy-file-icon", "root-icons/foamy-symbolic")
      }))
        break
      var symAnchor = t.trayAnchor(test.appIndex(t, "foamy-file-icon"))
      test.check(TrayModel.iconIsSymbolic(symAnchor.connectionIcon) && symAnchor.GraphicsInfo.api === GraphicsInfo.Software, "the -symbolic tray icon runs under the software renderer")
      symAnchor.grabToImage(function (image) {
        test.symbolicGrabbed = image.saveToFile(Quickshell.env("FOAMY_OUT") + "/symbolic-icon.png")
      })
      break
    case 152:
      if (!test.settle(function () {
        return test.symbolicGrabbed
      }, "the -symbolic tray icon's pixels are grabbed"))
        break
      status.setText(test.activeApps(7, "root-icons/folder.png"))
      test.stage = 102
      break
    case 102:
      if (!test.settle(function () {
        return test.fileIconRefused(t, "foamy-file-icon", "root-icons/folder.png")
      }, function () {
        return "a tray icon that names a folder stays empty: " + test.fileIconState(t, "foamy-file-icon", "root-icons/folder.png")
      }))
        break
      status.setText(test.activeApps(7, "root-icons/large.png"))
      break
    case 103:
      if (!test.settle(function () {
        return test.fileIconRefused(t, "foamy-file-icon", "root-icons/large.png")
      }, function () {
        return "a tray icon file over " + TrayModel.ICON_FILE_BYTES + " bytes stays empty: " + test.fileIconState(t, "foamy-file-icon", "root-icons/large.png")
      }))
        break
      status.setText(test.activeApps(7, "root-icons/scaled.png"))
      break
    case 104:
      if (!test.settle(function () {
        return test.fileIconRefused(t, "foamy-file-icon", "root-icons/scaled.png")
      }, function () {
        return "a PNG whose @2x name, which Qt opens on a scaled screen, is a FIFO stays empty: " + test.fileIconState(t, "foamy-file-icon", "root-icons/scaled.png")
      }))
        break
      status.setText(test.activeApps(7, "root-icons/link.png"))
      test.stage = 120
      break
    case 120:
      if (!test.settle(function () {
        return test.fileIconRefused(t, "foamy-file-icon", "root-icons/link.png")
      }, function () {
        return "a symlink to a PNG that only root can change stays empty: " + test.fileIconState(t, "foamy-file-icon", "root-icons/link.png")
      }))
        break
      status.setText(test.activeApps(7, "root-icons/swap.png"))
      test.stage = 105
      break
    case 105:
      if (!test.settle(function () {
        return test.fileIconShows(t, "foamy-file-icon", "root-icons/swap.png")
      }, function () {
        return "the next PNG that only root can change is drawn: " + test.fileIconState(t, "foamy-file-icon", "root-icons/swap.png")
      }))
        break
      // The app moves on, and the file it named becomes a FIFO.
      status.setText(test.activeApps(7, "root-icons/disconnected.png swap"))
      break
    case 106:
      if (!test.settle(function () {
        return test.fileIconShows(t, "foamy-file-icon", "root-icons/disconnected.png") && test.eventLog().indexOf("swapped swap.png") !== -1
      }, function () {
        return "the app moves on, and the file it named is swapped for a FIFO: " + test.fileIconState(t, "foamy-file-icon", "root-icons/disconnected.png")
      }))
        break
      status.setText(test.activeApps(7, "root-icons/swap.png"))
      break
    case 107:
      if (!test.settle(function () {
        return test.fileIconRefused(t, "foamy-file-icon", "root-icons/swap.png")
      }, function () {
        return "a file an app names anew is checked anew: swapped for a FIFO, it stays empty: " + test.fileIconState(t, "foamy-file-icon", "root-icons/swap.png")
      }))
        break
      test.check(test.eventLog().indexOf("/org/foamy/FileIcon/swap.png - icon opened") === -1, "and that FIFO is not opened")
      // The stand-in for stat holds the check of the next file.
      status.setText(test.activeApps(7, "root-icons/held-1.png"))
      break
    case 108:
      if (!test.settle(function () {
        return test.holds("held-1.png") === 1
      }, "the stand-in for stat holds the check of a file"))
        break
      // While that check runs, the app moves on and a WARP app joins whose
      // icon is its attention icon.
      status.setText(test.activeApps(7, "root-icons/disconnected.png") + "Active\n")
      break
    case 109:
      if (!test.settle(function () {
        return !!t.trayAnchor(test.appIndex(t, "foamy-warp")) && t.iconFiles.indexOf(test.homeIcon("root-icons/held-1.png")) < 0
      }, "a WARP app joins, and the file whose check is held leaves the tray"))
        break
      // The app names that file again before its check ends.
      status.setText(test.activeApps(7, "root-icons/held-1.png") + "Active\n")
      break
    case 110:
      if (!test.settle(function () {
        return t.iconFiles.indexOf(test.homeIcon("root-icons/held-1.png")) >= 0
      }, "the app names the file whose check is held again"))
        break
      statGate.setText("held-1.png\n")
      break
    case 111:
      if (!test.settle(function () {
        return test.holds("held-1.png") === 2 && test.fileIconShows(t, "foamy-file-icon", "root-icons/held-1.png")
      }, function () {
        return "a check whose file left the tray while it ran gives no answer: the file is checked again and drawn: " + test.holds("held-1.png") + " checks, " + test.fileIconState(t, "foamy-file-icon", "root-icons/held-1.png")
      }))
        break
      if (!test.settle(function () {
        return test.fileIconShows(t, "foamy-warp", "root-icons/connected.png")
      }, function () {
        return "a file that waited for the held check is checked after it: WARP's connection icon is drawn in place of its attention icon: " + test.fileIconState(t, "foamy-warp", "root-icons/connected.png")
      }))
        break
      // The stand-in never lets the next check go, so it times out.
      console.log("FOAMY EXPECT CHECK FAILURE held-forever.png (exit 124)")
      status.setText(test.activeApps(7, "root-icons/held-forever.png") + "Active\n")
      break
    case 112:
      if (!test.settle(function () {
        return test.fileIconRefused(t, "foamy-file-icon", "root-icons/held-forever.png")
      }, function () {
        return "a check that times out refuses the file: " + test.fileIconState(t, "foamy-file-icon", "root-icons/held-forever.png")
      }))
        break
      status.setText(test.activeApps(7, "root-icons/disconnected.png") + "Active\n")
      break
    case 113:
      if (!test.settle(function () {
        return test.fileIconShows(t, "foamy-file-icon", "root-icons/disconnected.png")
      }, function () {
        return "after a check timed out, the next file is checked and drawn: " + test.fileIconState(t, "foamy-file-icon", "root-icons/disconnected.png")
      }))
        break
      // A bar built while apps name their files, as for a monitor plugged in.
      test.configure("right", true, false)
      break
    case 114:
      if (!test.settle(function () {
        return !test.tray()
      }, "the tray goes"))
        break
      test.configure("right", true)
      break
    case 115:
      if (!test.settle(function () {
        var bar = test.tray()
        return !!bar && test.fileIconShows(bar, "foamy-file-icon", "root-icons/disconnected.png") && test.fileIconShows(bar, "foamy-warp", "root-icons/connected.png")
      }, function () {
        var bar = test.tray()
        return "a bar built while apps name icon files checks and draws them: " + (bar ? test.fileIconState(bar, "foamy-file-icon", "root-icons/disconnected.png") + "; WARP " + test.fileIconState(bar, "foamy-warp", "root-icons/connected.png") : "no tray")
      }))
        break
      // Two apps take turns. The one that comes first in the tray keeps
      // naming new files whose checks are held; the other one's file must
      // not wait for all of them.
      test.turnFirst = test.appIndex(test.tray(), "foamy-file-icon") < test.appIndex(test.tray(), "foamy-warp") ? "foamy-file-icon" : "foamy-warp"
      status.setText(test.turnApps("root-icons/held-a1.png", test.turnFirst === "foamy-file-icon" ? "root-icons/attention.png" : "root-icons/disconnected.png"))
      test.stage = 130
      break
    case 130:
      if (!test.settle(function () {
        return test.holds("held-a1.png") === 1
      }, "the check of the first app's next file is held"))
        break
      status.setText(test.turnApps("root-icons/held-a1.png", "root-icons/turn-b.png"))
      break
    case 131:
      if (!test.settle(function () {
        return t.iconFiles.indexOf(test.homeIcon("root-icons/turn-b.png")) >= 0
      }, "the second app names a file while that check is held"))
        break
      status.setText(test.turnApps("root-icons/held-a2.png", "root-icons/turn-b.png"))
      break
    case 132:
      if (!test.settle(function () {
        return t.iconFiles.indexOf(test.homeIcon("root-icons/held-a2.png")) >= 0 && t.iconFiles.indexOf(test.homeIcon("root-icons/held-a1.png")) < 0
      }, "the first app names another file before its check ends"))
        break
      statGate.setText("held-1.png\nheld-a1.png\n")
      break
    case 133:
      if (!test.settle(function () {
        return test.fileIconShows(t, test.turnSecond(), "root-icons/turn-b.png") && t.iconFileAnswers[test.homeIcon("root-icons/held-a2.png")] === undefined
      }, function () {
        return "while one app keeps naming new files whose checks are held, the other app's file gets its turn: " + test.fileIconState(t, test.turnSecond(), "root-icons/turn-b.png") + "; the first app's file has answer " + t.iconFileAnswers[test.homeIcon("root-icons/held-a2.png")]
      }))
        break
      statGate.setText("held-1.png\nheld-a1.png\nheld-a2.png\n")
      break
    case 134:
      if (!test.settle(function () {
        return test.fileIconShows(t, test.turnFirst, "root-icons/held-a2.png")
      }, "the first app's file is checked after it"))
        break
      status.setText(test.bothApps("root-icons/disconnected.png", "root-icons/attention.png"))
      break
    case 135:
      if (!test.settle(function () {
        return test.fileIconShows(t, "foamy-file-icon", "root-icons/disconnected.png") && test.fileIconShows(t, "foamy-warp", "root-icons/connected.png")
      }, "both apps' usual files are drawn again"))
        break
      // The stand-in for stat kills the next check's timeout.
      console.log("FOAMY EXPECT CHECK FAILURE kill-1.png (stopped by signal 9)")
      status.setText(test.bothApps("root-icons/kill-1.png", "root-icons/attention.png"))
      test.stage = 140
      break
    case 140:
      if (!test.settle(function () {
        return test.fileIconRefused(t, "foamy-file-icon", "root-icons/kill-1.png")
      }, function () {
        return "a check killed by a signal refuses the file: " + test.fileIconState(t, "foamy-file-icon", "root-icons/kill-1.png")
      }))
        break
      // The next one prints more than any stat run does.
      console.log("FOAMY EXPECT CHECK FAILURE flood-1.png (its output was cut)")
      status.setText(test.bothApps("root-icons/flood-1.png", "root-icons/attention.png"))
      break
    case 141:
      if (!test.settle(function () {
        return test.fileIconRefused(t, "foamy-file-icon", "root-icons/flood-1.png")
      }, function () {
        return "a check that prints more than any stat run refuses the file: " + test.fileIconState(t, "foamy-file-icon", "root-icons/flood-1.png")
      }))
        break
      // The next one cannot start: timeout's interpreter is missing.
      console.log("FOAMY EXPECT CHECK FAILURE nostart-1.png (it did not start)")
      status.setText(test.bothApps("root-icons/nostart-1.png no-timeout", "root-icons/attention.png"))
      break
    case 142:
      if (!test.settle(function () {
        return test.fileIconRefused(t, "foamy-file-icon", "root-icons/nostart-1.png")
      }, function () {
        return "a check that cannot start refuses the file: " + test.fileIconState(t, "foamy-file-icon", "root-icons/nostart-1.png")
      }))
        break
      status.setText(test.bothApps("root-icons/next-1.png", "root-icons/attention.png"))
      break
    case 143:
      if (!test.settle(function () {
        return test.fileIconShows(t, "foamy-file-icon", "root-icons/next-1.png")
      }, function () {
        return "after a check that could not start, the next file is checked and drawn: " + test.fileIconState(t, "foamy-file-icon", "root-icons/next-1.png")
      }))
        break
      test.check(test.eventLog().indexOf("stat ran glyph-icon.png") === -1, "an app drawn as a glyph gets no check of its icon file")
      test.finish()
      break
    }
    if (!test.waiting && !test.finished)
      driver.restart()
  }
  function nextOrientation() {
    Commons.Color.shellValues = {}
    if (++orientation < positions.length) {
      configure("right", true)
      stage = 0
      return
    }
    orientation = 0
    configure("right", true)
    stage = 30
  }
  function finish() {
    finished = true
    console.log("FOAMY RESULT " + checks + " checks on 4.5")
    console.log("FOAMY DONE")
    Qt.quit()
  }
  Timer {
    interval: 80000
    running: true
    onTriggered: {
      console.log("FOAMY FAIL timeout at stage " + test.stage)
      Qt.exit(1)
    }
  }
}

import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import Quickshell.Services.SystemTray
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
// Bar.qml (Omarchy 4.5) hosts Foamy Tray, and synthetic apps on a
// private D-Bus session supply tray items and DBusMenus. Covers the
// tray-section hooks (sectionHost, sectionEdge, sectionShown, tray layout,
// drag drop target), passive items, the open-panel mark, real mouse
// buttons and hover on the icons, the glyphs setting, and the menu's
// keyboard cursor, submenus, scrolling, Esc, Tab between app menus,
// activation and reset on close, real mouse clicks on a submenu row and an
// entry, right-click through a fake context-menu helper (success, failure,
// deadline, SIGKILL, and a missing helper as on Omarchy 4.5), trusted theme
// and in-memory menu artwork, rejected client files, pixmap fallbacks, and
// WARP connection and attention indicators.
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
  // The tray's helper deadline, while a stage shortens it.
  property int savedDeadline: 0
  property Process menuProcess: null
  readonly property var lookupActions: ["primary", "secondary", "close", "card", "app", "onlyMenu", "queued close", "unload"]
  property int lookupIndex: 0
  readonly property var ownerChanges: ["reconnect", "passive", "renamed", "passive duplicate"]
  property int ownerChangeIndex: 0
  readonly property string ownerChange: ownerChanges[ownerChangeIndex] || ""
  function menuPeers(selected, peer) {
    status.setText("Active\n".repeat(6) + "\n".repeat(5) + selected + "\n" + peer + "\n")
  }
  property int eventOffset: 0
  property bool lookupReleased: false
  Process {
    id: lookupBarrier
    command: ["/usr/bin/flock", "-x", "-w", "5", Quickshell.env("FOAMY_TRAY_HELPER_MODE") + ".lock", "/usr/bin/true"]
    onExited: function (exitCode, exitStatus) {
      test.lookupReleased = test.check(exitCode === 0 && exitStatus === 0, "the old lookup and its children released their lock")
    }
  }
  property string lastBarShot: ""
  property int warpIndex: 0
  readonly property var warpIcons: ["connected", "disconnected", "attention", "attention_disconnected"]
  property string warpFrame: ""
  property bool monochromeGrabbed: false
  property string passwordFrame: ""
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
  function clickIcon(index, button, widget) {
    var anchor = (widget || tray()).trayAnchor(index)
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
  // Enter in a menu. PanelKeyCatcher passes the held modifiers along on
  // Omarchy 4.6 (the version that added reorderableSideways), none on 4.5.
  function pressEnter(menu) {
    if (menu.reorderableSideways === undefined)
      menu.activateRequested()
    else
      menu.activateRequested(Qt.NoModifier)
  }
  // The context-menu helper's runs (tests/runtime.py), one "helper <args>" line each.
  function helperRuns() {
    return eventLog().split("\n").filter(function (line) {
      return line.indexOf("helper ") === 0 && line !== "helper stopped"
    })
  }
  function anchorFor(t, id) {
    return t ? t.trayAnchor(appIndex(t, id)) : null
  }
  function showsImage(t, id, source) {
    var anchor = anchorFor(t, id)
    if (!anchor)
      return false
    var images = iconParts(anchor).images
    return images.length === 1 && String(images[0].source) === source && images[0].status === (source ? Image.Ready : Image.Null)
  }
  function warpMatches(t, state) {
    var anchor = anchorFor(t, "foamy-warp")
    if (!anchor)
      return false
    var parts = iconParts(anchor)
    var dot = anchor.children.find(function (item) {
      return item.objectName === "warpAttentionDot"
    })
    var offline = anchor.children.find(function (item) {
      return item.objectName === "warpOfflineMark"
    })
    var filename = state.endsWith("disconnected") ? "disconnected.png" : "connected.png"
    var packaged = Quickshell.env("FOAMY_TEST_WARP_PNGS").split(",").indexOf(filename) !== -1
    if (!dot || dot.visible !== state.startsWith("attention") || !offline || offline.visible !== (!packaged && state.endsWith("disconnected")))
      return false
    if (packaged)
      return parts.glyphs.length === 0 && test.showsImage(t, "foamy-warp", "file:///usr/lib/warp/data/flutter_assets/assets/tray_icons/pngs/" + filename)
    return parts.images.length === 0 && parts.glyphs.length > 0 && parts.glyphs[0].text === "\u{e792}"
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
        test.lastBarShot = name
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
  // How the fake helper ends (tests/runtime.py), written before the click.
  FileView {
    id: helperMode
    path: Quickshell.env("FOAMY_TRAY_HELPER_MODE")
    blockWrites: true
    onSaveFailed: function (error) {
      test.check(false, "writing the helper mode failed: " + FileViewError.toString(error))
    }
  }
  FileView {
    id: events
    path: Quickshell.env("FOAMY_TRAY_EVENTS")
    blockLoading: true
    printErrors: false
  }
  readonly property var lightTheme: ({
      "bar.background": "#fafafa",
      "bar.text": "#202020",
      "popups.background": "#fafafa",
      "popups.text": "#202020",
      "popups.border": "#404040"
    })

  // An item grab excludes the bar behind it. Paint the fixture bar colour
  // below the WARP delegate to measure the contrast as displayed.
  Component {
    id: warpBackdrop
    Rectangle {
      anchors.fill: parent
      z: -1
      color: test.bar.background
    }
  }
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
        test.second = test.appIndex(t, "asterisk")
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
      test.check(TrayModel.fallbackGlyph({
        id: "steam"
      }) === String.fromCharCode(0xf1b6) && TrayModel.fallbackGlyph({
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
      var icons = test.menuIconSources(m)
      test.check(JSON.stringify(icons) === JSON.stringify(["image://icon/plus"]), "only the installed theme icon reaches a menu image: " + icons)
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
      test.pressEnter(m)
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
      test.pressEnter(m)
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
      test.pressEnter(m)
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
      test.pressEnter(m)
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
        return !!t.showWindowAction(anchor.windowApp, anchor.windowAppMenuModel)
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
      var secondIcon = t.trayAnchor(test.appIndex(t, "asterisk"))
      ev.mouseMove(secondIcon, secondIcon.width / 2, secondIcon.height / 2, -1, Qt.NoButton, Qt.NoModifier)
      break
    case 62:
      // The host shows a tooltip only while the icon reports the hover.
      if (!test.settle(function () {
        return bar.tooltipShown && bar.tooltipTarget === t.trayAnchor(test.appIndex(t, "asterisk"))
      }, "hovering an icon shows its tooltip through the host"))
        break
      var hoverLines = bar.tooltipText.split("\n")
      test.check(bar.tooltipText.indexOf("<b>Second</b> AAA") === 0 && hoverLines.length <= FoamyText.TOOLTIP_LINES && hoverLines.every(function (line) {
        return line.length <= FoamyText.TOOLTIP_CHARS
      }), "a hovered app's oversized tooltip reaches the host bounded: " + hoverLines.length + " lines, " + bar.tooltipText.length + " chars")
      var hoveredSecond = t.trayAnchor(test.appIndex(t, "asterisk"))
      test.clickIcon(test.appIndex(t, "asterisk"), Qt.RightButton)
      test.check(t.trayMenuOpen && !bar.tooltipShown && bar.tooltipTarget === null, "opening an icon's menu hides its tooltip")
      test.check(!hoveredSecond.tooltipHovered, "an icon suppresses tooltipHovered while its menu is open")
      bar.showTooltip(hoveredSecond, t.trayTooltip(t.trayItems[test.appIndex(t, "asterisk")]))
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
      test.stage = 159
      break
    case 159:
      if (!test.settle(function () {
        return test.helperRuns().length === 1 && !t.contextMenuRunning
      }, "the first right-click finishes before testing activation"))
        break
      test.clickIcon(test.plain, Qt.LeftButton)
      test.clickIcon(test.plain, Qt.MiddleButton)
      test.stage = 63
      break
    case 63:
      // D-Bus keeps one connection's calls in order: once the middle-click's
      // call is in, any call of the clicks before it is too.
      if (!test.settle(function () {
        return test.eventLog().indexOf("/org/foamy/Plain - secondary-activate") !== -1 && test.helperRuns().length > 0 && !t.contextMenuRunning
      }, "a middle-click on it reaches the app, and the right-click's helper ends"))
        break
      var plainLog = test.eventLog().split("\n").filter(function (line) {
        return line.indexOf("/org/foamy/Plain ") === 0
      })
      test.check(JSON.stringify(plainLog) === JSON.stringify(["/org/foamy/Plain - activate", "/org/foamy/Plain - secondary-activate"]), "left-click activates, middle-click secondary-activates, right-click calls no D-Bus method: " + JSON.stringify(plainLog))
      test.check(JSON.stringify(test.helperRuns()) === JSON.stringify(["helper foamy-plain"]), "right-click asks the context-menu helper, once, to have the app draw its own menu: " + JSON.stringify(test.helperRuns()))
      test.savedDeadline = t.contextMenuDeadline
      t.contextMenuDeadline = 600
      helperMode.setText("hang")
      test.clickIcon(test.appIndex(t, "foamy-test"), Qt.RightButton)
      test.stage = 151
      break
    case 151:
      if (!test.settle(function () {
        return t.trayMenuOpen && t.menuPopup.visible
      }, "an app's D-Bus menu opens"))
        break
      test.clickIcon(test.plain, Qt.RightButton)
      test.check(!t.trayMenuOpen && t.contextMenuRunning, "right-click on an app that draws its own menu closes the open menu card and starts the helper")
      test.clickIcon(test.plain, Qt.RightButton)
      break
    case 152:
      if (!test.settle(function () {
        return test.eventLog().indexOf("helper stopped") !== -1 && !t.contextMenuRunning
      }, "a helper that does not finish is stopped at its deadline"))
        break
      test.check(test.helperRuns().length === 2, "a right-click while the helper runs starts no second one: " + JSON.stringify(test.helperRuns()))
      helperMode.setText("stubborn")
      test.clickIcon(test.plain, Qt.RightButton)
      test.stage = 156
      break
    case 156:
      if (!test.settle(function () {
        return test.helperRuns().length === 3 && !t.contextMenuRunning
      }, "a helper that ignores SIGTERM is killed after its deadline"))
        break
      helperMode.setText("fail")
      test.clickIcon(test.plain, Qt.RightButton)
      test.stage = 153
      break
    case 153:
      if (!test.settle(function () {
        return test.helperRuns().length === 4 && !t.contextMenuRunning
      }, "a failing helper ends"))
        break
      test.check(!t.trayMenuOpen && !t.menuPopup.open, "a failing helper opens no menu card")
      test.check(t.trayAnchor(test.plain).tooltipText() === FoamyI18n.t("Could not open this app’s menu."), "the clicked icon explains a failed menu request")
      // A missing working directory makes QProcess fail before it can exec
      // the timeout wrapper. An inner command exiting 127 cannot test this.
      test.menuProcess = t.resources.find(child => child instanceof Process && child.command.includes(t.appMenuPath))
      test.menuProcess.workingDirectory = Quickshell.env("FOAMY_OUT") + "/missing-directory"
      t.contextMenuDeadline = 60000
      helperMode.setText("")
      test.clickIcon(test.plain, Qt.RightButton)
      break
    case 154:
      if (!test.settle(function () {
        return !t.contextMenuRunning
      }, "a helper that cannot start ends at once"))
        break
      test.check(test.helperRuns().length === 4 && !t.trayMenuOpen && !t.menuPopup.open, "a failed start runs no helper and opens no card")
      test.check(t.trayAnchor(test.plain).tooltipText() === FoamyI18n.t("Could not open this app’s menu."), "the clicked icon explains a failed process start")
      test.menuProcess.workingDirectory = ""
      t.contextMenuDeadline = test.savedDeadline
      test.clickIcon(test.plain, Qt.RightButton)
      break
    case 155:
      if (!test.settle(function () {
        return test.helperRuns().length === 5 && !t.contextMenuRunning
      }, "the helper runs again after a failed start"))
        break
      helperMode.setText("hang")
      t.contextMenuDeadline = 60000
      test.clickIcon(test.plain, Qt.RightButton)
      test.stage = 157
      break
    case 157:
      if (!test.settle(function () {
        return test.helperRuns().length === 6
      }, "the old app's lookup has started"))
        break
      test.clickIcon(test.appIndex(t, "foamy-test"), Qt.RightButton)
      break
    case 158:
      if (!test.settle(function () {
        return t.trayMenuOpen && !t.contextMenuRunning
      }, "opening a new D-Bus menu cancels the old app's lookup"))
        break
      t.close()
      t.contextMenuDeadline = test.savedDeadline
      helperMode.setText("")
      status.setText("Active\n".repeat(6))
      // Two slots exercise the host's shared widget list, as on two bars.
      bar.barConfig = {
        position: test.positions[test.orientation],
        layout: {
          left: ["foamy.tray"],
          center: [],
          right: ["foamy.tray"],
          tray: []
        }
      }
      test.stage = 170
      break
    case 170:
      test.menuPeers("Active menu-app", "")
      break
    case 171:
      if (!test.settle(() => test.anchorFor(t, "menu-app") && !t.contextMenuRunning, "the selected menu app is ready"))
        break
      t.contextMenuDeadline = 60000
      test.eventOffset = test.eventLog().length
      helperMode.setText("delay")
      test.clickIcon(test.appIndex(t, "menu-app"), Qt.RightButton)
      break
    case 172:
      if (!test.settle(() => test.eventLog().slice(test.eventOffset).includes("lookup ready menu-app"), "the app menu lookup is delayed before resolving its destination"))
        break
      if (test.ownerChange === "reconnect")
        test.menuPeers("", "")
      else if (test.ownerChange === "passive")
        test.menuPeers("Passive menu-app", "")
      else if (test.ownerChange === "renamed")
        test.menuPeers("Active renamed-menu", "")
      else
        test.menuPeers("Active menu-app", "Passive menu-app")
      break
    case 173:
      if (test.ownerChange === "passive duplicate") {
        if (!test.settle(() => SystemTray.items.values.filter(item => item.id === "menu-app").length === 2, "the passive duplicate is registered"))
          break
      } else if (!test.settle(() => !test.anchorFor(t, "menu-app"), "the selected Id disappears from the bar"))
        break
      if (test.ownerChange === "reconnect")
        test.menuPeers("Active menu-app", "")
      break
    case 174:
      if (test.ownerChange === "reconnect" && !test.settle(() => !!test.anchorFor(t, "menu-app"), "a new app connection reuses the selected Id"))
        break
      // The other app must never receive a delayed click, even when its Id
      // is once again the only visible match.
      if (test.ownerChange !== "reconnect" && !test.settle(() => !t.contextMenuRunning, test.ownerChange + " cancels the lookup before release"))
        break
      helperMode.setText("release")
      test.lookupReleased = false
      lookupBarrier.running = true
      break
    case 175:
      if (!test.settle(() => test.lookupReleased && !t.contextMenuRunning, "all delayed lookup processes have exited"))
        break
      test.check(!test.eventLog().slice(test.eventOffset).includes(" - context-menu"), test.ownerChange + " delivers no app menu")
      if (test.ownerChange === "reconnect") {
        test.clickIcon(test.appIndex(t, "menu-app"), Qt.RightButton)
        test.stage = 177
        break
      }
      test.menuPeers("", "")
      break
    case 177:
      if (!test.settle(() => !t.contextMenuRunning && test.eventLog().slice(test.eventOffset).includes("/org/foamy/MenuApp - context-menu"), "a fresh click reaches the replacement app"))
        break
      test.menuPeers("", "")
      test.stage = 176
      break
    case 176:
      if (!test.settle(() => !SystemTray.items.values.some(item => item.title === "Menu fixture"), "the fixture apps leave the watcher"))
        break
      test.stage = ++test.ownerChangeIndex < test.ownerChanges.length ? 170 : 160
      break
    case 160:
      if (!test.settle(function () {
        return test.bar.moduleWidgets("foamy.tray").length === 2 && test.bar.moduleWidgets("foamy.tray").every(widget => test.anchorFor(widget, "foamy-path-icon") && !widget.menuPopup.visible)
      }, "both apps that draw menus are available and the previous card is closed"))
        break
      t.contextMenuDeadline = 60000
      helperMode.setText("delay")
      test.eventOffset = test.eventLog().length
      test.clickIcon(test.appIndex(t, "foamy-plain"), Qt.RightButton)
      break
    case 161:
      if (!test.settle(function () {
        return test.eventLog().slice(test.eventOffset).includes("lookup ready foamy-plain")
      }, "the old helper is waiting before its ContextMenu call"))
        break
      const action = test.lookupActions[test.lookupIndex]
      const peer = test.bar.moduleWidgets("foamy.tray")[1]
      const app = test.appIndex(t, "foamy-path-icon")
      if (action === "primary" || action === "secondary")
        test.clickIcon(test.appIndex(t, "foamy-test"), action === "primary" ? Qt.LeftButton : Qt.MiddleButton, peer)
      else if (action === "close")
        peer.close()
      else if (action === "card")
        test.clickIcon(test.appIndex(t, "asterisk"), Qt.LeftButton)
      else if (action === "unload")
        test.configure("right", true, false)
      else {
        test.clickIcon(app, action === "onlyMenu" ? Qt.LeftButton : Qt.RightButton)
        if (action === "app")
          test.clickIcon(app, Qt.RightButton, peer)
        else if (action === "queued close")
          t.close()
      }
      break
    case 162:
      if (test.lookupActions[test.lookupIndex] === "unload" && !test.settle(function () {
        return !test.tray()
      }, "the tray unloads with a lookup in flight"))
        break
      helperMode.setText("release")
      test.lookupReleased = false
      lookupBarrier.running = true
      break
    case 163:
      const reason = test.lookupActions[test.lookupIndex]
      if (!test.settle(function () {
        return test.lookupReleased && test.bar.moduleWidgets("foamy.tray").every(widget => !widget.contextMenuRunning)
      }, reason + " settles all requested menus"))
        break
      const observed = test.eventLog().slice(test.eventOffset).trim().split("\n")
      test.check(!observed.includes("/org/foamy/Plain - context-menu"), reason + " cancels the old ContextMenu call: " + observed)
      if (reason === "app" || reason === "onlyMenu") {
        test.check(observed.filter(line => line === "/org/foamy/PathIcon - context-menu").length === 1 && observed.filter(line => line === "helper foamy-path-icon").length === 1, reason + " opens only the newer app menu, once: " + observed)
      } else if (reason === "queued close")
        test.check(!observed.includes("/org/foamy/PathIcon - context-menu"), "closing the tray also discards the replacement lookup")
      else if (reason === "card") {
        test.check(t.trayMenuOpen && t.activeTrayItem.id === "asterisk", "ItemIsMenu primary click opens its exported menu")
        t.close()
      } else if (reason === "primary" || reason === "secondary") {
        if (!test.settle(function () {
          return test.eventLog().slice(test.eventOffset).includes("/org/foamy/One - " + (reason === "primary" ? "activate" : "secondary-activate"))
        }, reason + " activation reaches its app"))
          break
      }
      if (++test.lookupIndex < test.lookupActions.length) {
        test.stage = 160
        break
      }
      helperMode.setText("")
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
      test.stage = 64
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
      Commons.Color.shellValues = test.shots ? ({}) : test.lightTheme
      test.configure("right", true)
      status.setText("Active\n".repeat(8) + "Active connected.png\nActive\n")
      break
    case 67:
      if (!test.settle(function () {
        return t.trayItems.length === 10 && test.showsImage(t, "warp-themed", "image://icon/plus")
      }, "all ten apps join and the monochrome theme icon is drawn"))
        break
      test.check(test.showsImage(t, "foamy-path-icon", "") && test.showsImage(t, "foamy-dir-icon", ""), "both an absolute path and an app-only icon name leave the image empty")
      test.check(test.showsImage(t, "asterisk", "image://icon/asterisk"), "a deferred pixmap uses the installed theme icon matching its tray ID")
      var generic = test.iconParts(test.anchorFor(t, "foamy-plain"))
      test.check(generic.glyphs.length > 0 && generic.images.length === 0, "a deferred pixmap without a matching theme icon has a visible fallback")
      var steamParts = test.iconParts(test.anchorFor(t, "steam"))
      test.check(steamParts.images.length === 0 && steamParts.glyphs[0].text === "\u{f1b6}", "Steam keeps its glyph when its icon names a file")
      var monochrome = test.anchorFor(t, "warp-themed")
      test.check(monochrome.GraphicsInfo.api === GraphicsInfo.Software, "the monochrome theme icon uses software rendering")
      monochrome.grabToImage(function (image) {
        test.monochromeGrabbed = image.saveToFile(Quickshell.env("FOAMY_OUT") + "/monochrome-icon.png")
      })
      break
    case 68:
      var state = test.warpIcons[test.warpIndex]
      if (!test.settle(function () {
        return test.monochromeGrabbed && Qt.colorEqual(test.bar.background, Commons.Color.bar.background) && test.warpMatches(t, state)
      }, "WARP draws its " + state + " connection icon and badge state"))
        break
      const warp = test.anchorFor(t, "foamy-warp")
      if (test.warpIndex === 0)
        warpBackdrop.createObject(warp)
      warp.grabToImage(function (frame) {
        if (frame.saveToFile(Quickshell.env("FOAMY_OUT") + "/warp-" + state + ".png"))
          test.warpFrame = state
      })
      test.shot("warp-" + state)
      break
    case 69:
      // A grab is asynchronous. Keep the item and its state until the frame is saved.
      if (!test.settle(function () {
        const state = test.warpIcons[test.warpIndex]
        return test.warpFrame === state && (!test.shots || test.lastBarShot === "warp-" + state)
      }, "the bar frame is saved before the reported WARP state changes"))
        break
      if (++test.warpIndex < test.warpIcons.length) {
        status.setText("Active\n".repeat(8) + "Active " + test.warpIcons[test.warpIndex] + ".png\nActive\n")
        test.stage = 68
      } else {
        test.configure("right", true, true, {
          id: "foamy.tray",
          glyphs: {
            "foamy-warp": "W"
          }
        })
        test.stage = 109
      }
      break
    case 109:
      if (!test.settle(function () {
        const anchor = test.anchorFor(t, "foamy-warp")
        if (!anchor)
          return false
        const parts = test.iconParts(anchor)
        return parts.images.length === 0 && parts.glyphs.some(glyph => glyph.text === "W") && !anchor.children.some(item => item.objectName === "warpAttentionDot" && item.visible)
      }, "the configured WARP glyph replaces the packaged or fallback artwork and its badge"))
        break
      test.configure("right", true, false)
      test.stage = 100
      break
    case 100:
      if (!test.settle(function () {
        return !test.tray()
      }, "the bar releases its tray"))
        break
      test.configure("right", true)
      break
    case 101:
      if (!test.settle(function () {
        return test.warpMatches(test.tray(), "attention_disconnected") && test.showsImage(test.tray(), "foamy-path-icon", "")
      }, "a rebuilt tray restores WARP's state and rejects the client's path"))
        break
      if (!test.settle(function () {
        const password = test.anchorFor(t, "1Password_status_icon_2")
        return password && (!password.windowApp || password.windowAppMenuModel && password.windowAppMenuModel.rowCount() > 0)
      }, "the conflicting Spotify title has finished loading its click target"))
        break
      test.clickIcon(test.appIndex(t, "1Password_status_icon_2"), Qt.LeftButton)
      break
    case 102:
      if (!test.settle(function () {
        return test.eventLog().indexOf("/StatusNotifierItem - activate") !== -1
      }, "the 1Password ID receives activation even when its title is Spotify"))
        break
      test.capturePassword(t, "first")
      break
    case 103:
      if (!test.settle(function () {
        return test.passwordFrame === "first"
      }, "the first native 1Password image is drawn"))
        break
      status.setText("Active\n".repeat(8) + "Active attention_disconnected.png\nActive second\n")
      break
    case 104:
      test.capturePassword(t, "second")
      break
    case 105:
      if (!test.settle(function () {
        return test.passwordFrame === "second"
      }, "the changed native 1Password image is drawn"))
        break
      status.setText("Active\n".repeat(8) + "Active attention_disconnected.png\nActive invalid\n")
      break
    case 106:
      if (!test.settle(function () {
        return test.iconParts(test.anchorFor(t, "1Password_status_icon_2")).images.length === 0
      }, "malformed native bytes clear the old 1Password image"))
        break
      test.configure("right", true, true, {
        id: "foamy.tray",
        glyphs: {
          "1password": "X"
        }
      })
      status.setText("Active\n".repeat(8) + "Active attention_disconnected.png\nActive first\n")
      break
    case 107:
      if (!test.settle(function () {
        const parts = test.iconParts(test.anchorFor(t, "1Password_status_icon_2"))
        return parts.images.length === 0 && parts.glyphs.some(glyph => glyph.text === "X")
      }, "the configured 1Password glyph overrides the native frame"))
        break
      test.configure("right", true)
      break
    case 108:
      if (!test.settle(function () {
        const parts = test.iconParts(test.anchorFor(t, "1Password_status_icon_2"))
        return parts.glyphs.length === 0 && parts.images.length === 1 && parts.images[0].status === Image.Ready
      }, "removing the override restores the native image"))
        break
      test.eventOffset = test.eventLog().length
      bar.barConfig = {
        position: test.positions[test.orientation],
        layout: {
          left: ["foamy.tray"],
          center: [],
          right: ["foamy.tray"],
          tray: []
        }
      }
      status.setText("Active\n".repeat(10) + "Active first\n")
      test.stage = 110
      break
    case 110:
      if (!test.settle(function () {
        const widgets = test.bar.moduleWidgets("foamy.tray")
        return widgets.length === 2 && widgets.every(widget => test.nativeSource(widget, "discord_status_icon_1") && test.nativeSource(widget, "1Password_status_icon_2"))
      }, "Discord and 1Password draw native images simultaneously on both tray widgets"))
        break
      test.captureDiscord(t, "first")
      break
    case 111:
      if (!test.settle(() => test.discordGrabbed === "first", "Discord's first icon was rendered"))
        break
      status.setText("Active\n".repeat(10) + "Active second\n")
      break
    case 112:
      if (!test.settle(function () {
        return test.bar.moduleWidgets("foamy.tray").every(widget => {
          const next = test.nativeSource(widget, "discord_status_icon_1")
          return next && next !== test.lastDiscordSource && test.nativeSource(widget, "1Password_status_icon_2") === test.otherSource
        })
      }, "Discord refreshes on both widgets while 1Password keeps its own frame"))
        break
      test.check(test.eventLog().slice(test.eventOffset).split("\n").filter(line => line === "/org/foamy/Discord - pixmap-second").length === 1, "both widgets share a single read of Discord's updated frame")
      test.captureDiscord(t, "second")
      break
    case 113:
      if (!test.settle(() => test.discordGrabbed === "second", "Discord's updated icon was rendered"))
        break
      test.configure("right", true, true, {
        id: "foamy.tray",
        glyphs: {
          discord: "D"
        }
      })
      break
    case 114:
      if (!test.settle(function () {
        const anchor = test.anchorFor(test.tray(), "discord_status_icon_1")
        return anchor && test.iconParts(anchor).glyphs.some(glyph => glyph.text === "D") && !test.iconParts(anchor).images.length
      }, "a configured Discord glyph overrides the published image"))
        break
      test.configure("right", true)
      break
    case 115:
      if (!test.settle(() => test.nativeSource(test.tray(), "discord_status_icon_1") === test.lastDiscordSource, "removing the override restores Discord's current frame"))
        break
      status.setText("Active\n".repeat(10) + "Active invalid\n")
      break
    case 116:
      if (!test.settle(function () {
        const anchor = test.anchorFor(t, "discord_status_icon_1")
        return test.eventLog().slice(test.eventOffset).includes("/org/foamy/Discord - pixmap-invalid") && anchor && test.iconParts(anchor).glyphs.some(glyph => glyph.text === "\u{f2d0}") && !test.iconParts(anchor).images.length
      }, "invalid Discord data clears the frame and shows a fallback glyph"))
        break
      status.setText("Active\n".repeat(10) + "Gone\n")
      break
    case 117:
      if (!test.settle(() => test.appIndex(t, "discord_status_icon_1") === -1 && test.nativeSource(t, "1Password_status_icon_2") === test.otherSource, "disconnecting Discord removes its item and preserves 1Password"))
        break
      status.setText("Active\n".repeat(10) + "Active first\n")
      break
    case 118:
      if (!test.settle(() => test.nativeSource(t, "discord_status_icon_1") === test.firstDiscordSource, "a new Discord owner reusing the Id draws its own frame"))
        break
      status.setText("Active\n".repeat(10) + "Active first\n\n\nfill-registry\n")
      break
    case 119:
      if (!test.settle(() => SystemTray.items.values.length === 65, "the watcher has 65 registered apps including passive items"))
        break
      helperMode.setText("delay")
      test.clickIcon(test.appIndex(t, "foamy-plain"), Qt.RightButton)
      test.check(!t.contextMenuRunning, "65 registered apps: the click starts no menu helper")
      test.check(test.anchorFor(t, "foamy-plain").tooltipText() === FoamyI18n.t("This menu is unavailable with more than 64 registered tray items."), "the clicked icon explains the registration limit")
      test.finish()
      break
    }
    if (!test.waiting && !test.finished)
      driver.restart()
  }
  property string lastDiscordSource: ""
  property string firstDiscordSource: ""
  property string otherSource: ""
  property string discordGrabbed: ""
  function nativeSource(widget, id) {
    const anchor = anchorFor(widget, id)
    const images = anchor ? iconParts(anchor).images : []
    return images.length === 1 && images[0].status === Image.Ready && String(images[0].source).startsWith("data:image/png;base64,") ? String(images[0].source) : ""
  }
  function captureDiscord(widget, frame) {
    lastDiscordSource = nativeSource(widget, "discord_status_icon_1")
    if (frame === "first")
      firstDiscordSource = lastDiscordSource
    otherSource = nativeSource(widget, "1Password_status_icon_2")
    anchorFor(widget, "discord_status_icon_1").grabToImage(function (image) {
      if (image.saveToFile(Quickshell.env("FOAMY_OUT") + "/discord-" + frame + ".png"))
        discordGrabbed = frame
    })
  }
  property string lastPasswordSource: ""
  function capturePassword(t, frame) {
    const anchor = anchorFor(t, "1Password_status_icon_2")
    if (!settle(function () {
      const images = iconParts(anchor).images
      return images.length === 1 && images[0].status === Image.Ready && String(images[0].source) !== lastPasswordSource
    }, "1Password draws its " + frame + " native image"))
      return
    lastPasswordSource = String(iconParts(anchor).images[0].source)
    anchor.grabToImage(function (image) {
      if (image.saveToFile(Quickshell.env("FOAMY_OUT") + "/password-" + frame + ".png"))
        passwordFrame = frame
    })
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
    console.log("FOAMY RESULT " + checks + " checks")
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

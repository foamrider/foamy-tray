import Quickshell
import QtQuick
import QtQuick.Effects
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.SystemTray
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "kit"
import "TrayModel.js" as TrayModel
import "kit/FoamyText.js" as FoamyText

BarWidget {
  id: root
  moduleName: "foamy.tray"

  property bool trayMenuOpen: false
  property var activeTrayItem: null
  property var activeTrayAnchor: null
  property var menuTooltipSuppressedAnchor: null
  readonly property var hostBar: bar
  // The 4.5 bar puts its open-panel mark under this item: the icon whose
  // menu is open, not the middle of the whole tray. It stays named while a
  // closed menu's card fades out, as the bar fades the mark out with it.
  // The bar places the mark only when this item changes, not when the item
  // moves later, so reanchorAfterLayout sets markReleased for a moment to
  // name it again.
  property bool markReleased: false
  readonly property Item openPanelIndicatorItem: (trayMenuOpen || trayMenuPopup.visible) && !markReleased ? activeTrayAnchor : null
  // The open menu's card and its body (TrayMenu, built on first open).
  readonly property alias menuPopup: trayMenuPopup
  readonly property Item trayMenu: trayMenuPopup.bodyItem
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  // Passive items opt out through the status notifier protocol. No app is filtered by name.
  readonly property var trayItems: SystemTray.items.values.filter(function (item) {
    return item.status !== Status.Passive
  })
  readonly property int trayItemExtent: Style.bar.iconSlot

  // The icon files the tray's apps name by an absolute path
  // (TrayModel.iconFile), WARP's after its own mapping, as TrayItem names
  // them. An app drawn as a glyph never loads its file, so it gets no check.
  readonly property var iconFiles: {
    var glyphs = root.setting("glyphs", null)
    return trayItems.filter(function (item) {
      return TrayModel.replacementGlyph(item, glyphs) === ""
    }).map(function (item) {
      return TrayModel.iconFile(TrayModel.warpConnectionIcon(item))
    }).filter(function (file, index, files) {
      return file !== "" && files.indexOf(file) === index
    })
  }
  // The check's answer for each of them: true when the bar may open the
  // file (trayIconSource). An answer lasts only while an app names its file,
  // so icons the bar builds again don't wait, and a file an app names anew
  // is always checked anew: no answer outlives a file that changed since.
  property var iconFileAnswers: ({})
  // Where the next check starts in iconFiles, so that every app gets its
  // turn while another one keeps changing its icon.
  property int iconFileTurn: 0
  // Also runs as the bar is built (the binding's first value), so a bar
  // made while apps name their files, for a monitor plugged in, checks them.
  onIconFilesChanged: {
    var answers = {}
    iconFiles.forEach(function (file) {
      if (iconFileAnswers[file] !== undefined)
        answers[file] = iconFileAnswers[file]
    })
    if (Object.keys(answers).length !== Object.keys(iconFileAnswers).length)
      iconFileAnswers = answers
    // The running check's file has left the tray: its answer is stale.
    if (iconFileCheck.file !== "" && iconFiles.indexOf(iconFileCheck.file) < 0)
      iconFileCheck.stale = true
    checkIconFiles()
  }

  // Starts the check of the next file without an answer, one at a time.
  function checkIconFiles() {
    if (iconFileCheck.file !== "" || iconFileCheck.running)
      return
    var start = iconFileTurn < iconFiles.length ? iconFileTurn : 0
    var file = iconFiles.slice(start).concat(iconFiles.slice(0, start)).find(function (named) {
      return iconFileAnswers[named] === undefined
    })
    if (file === undefined)
      return
    iconFileTurn = iconFiles.indexOf(file) + 1
    iconFileCheck.file = file
    iconFileCheck.stale = false
    iconFileCheck.command = TrayModel.iconFileCommand(file)
    iconFileCheck.running = true
  }

  // The one way a check ends: exited, or couldn't start (then Quickshell
  // emits no exited(), only running -> false). stat exits 1 when a path is
  // missing, as most @Nx names are. Any other end (a check that timed out,
  // was stopped, couldn't start or printed more than any stat run prints)
  // refuses the file and says so in the log. A check whose file left the
  // tray while it ran gives no answer.
  function iconFileChecked(code, status, output, cut) {
    var file = iconFileCheck.file
    if (file === "")
      return
    iconFileCheck.file = ""
    var failure = code < 0 ? "it did not start" : status !== 0 ? "stopped by signal " + code : code !== 0 && code !== 1 ? "exit " + code : cut ? "its output was cut" : ""
    if (failure !== "")
      console.warn("foamy.tray: the check of icon file " + file + " failed (" + failure + "); its icon stays empty")
    if (iconFileCheck.stale)
      return
    var answers = Object.assign({}, iconFileAnswers)
    answers[file] = failure === "" && TrayModel.iconFileSafe(file, output)
    iconFileAnswers = answers
  }

  // When a bar goes (its monitor unplugged) during a check, Quickshell 0.3.2
  // sends TERM to timeout, which passes it on to stat: no check outlives
  // its bar.
  Process {
    id: iconFileCheck
    // The file this run checks; "" while no check runs.
    property string file: ""
    // Its file left the tray during the run.
    property bool stale: false
    // Bounded: a stat that prints more than TrayModel.ICON_FILE_OUTPUT_LIMIT
    // is no stat the tray knows (`truncated` refuses the file).
    stdout: FoamyBoundedCollector {
      id: iconFileOutput
      limit: TrayModel.ICON_FILE_OUTPUT_LIMIT
    }
    onStarted: iconFileOutput.clear()
    onExited: function (code, status) {
      root.iconFileChecked(code, status, iconFileOutput.text, iconFileOutput.truncated)
    }
    onRunningChanged: {
      if (running)
        return
      root.iconFileChecked(-1, 0, "", false)
      Qt.callLater(root.checkIconFiles)
    }
  }

  // The bar parents its tray-section widgets here. Keep them alongside the
  // app icons, with no drawer.
  readonly property Item sectionHost: sectionArea
  readonly property string sectionEdge: root.fixedEdge === "start" ? "start" : "end"
  readonly property bool sectionAtStart: sectionEdge === "end"
  readonly property bool sectionDragActive: !!bar && bar.traySectionDragActive === true
  readonly property int sectionCount: bar && bar.layoutConfig && Array.isArray(bar.layoutConfig.tray) ? bar.layoutConfig.tray.length : 0
  readonly property real sectionExtent: root.vertical ? sectionArea.height : sectionArea.width
  readonly property var sectionShown: sectionExtent > 0 ? {
    x: sectionArea.x,
    y: sectionArea.y,
    width: sectionArea.width,
    height: sectionArea.height
  } : null

  // Submenu drill-down state. QsMenuEntry.display() renders a *platform* menu,
  // which Quickshell refuses unless the shell root sets `//@ pragma
  // UseQApplication` - omarchy's shell.qml does not, so every submenu click was
  // a silent no-op ("Cannot display PlatformMenuEntry as quickshell was not
  // started in QApplication mode" in the shell log) and apps whose whole UI is
  // submenus, e.g. radiotray-ng's station list, were unusable. QsMenuEntry
  // inherits QsMenuHandle, so a child entry can feed a nested QsMenuOpener and
  // render inside this popup instead of going through the platform. Each level
  // keeps its own live opener: a child entry is owned by its parent opener's
  // model, so collapsing the stack to a single opener would destroy the very
  // entry being displayed (submenu turns up empty).
  property var submenuStack: []
  readonly property int submenuDepth: submenuStack.length
  readonly property string currentTitle: submenuDepth > 0 ? submenuStack[submenuDepth - 1].title : ""
  readonly property var currentChildren: submenuDepth > 0 ? submenuStack[submenuDepth - 1].opener.children : trayMenuOpener.children

  // Changing level rebuilds the row delegates synchronously, so the next
  // row lands under a cursor that hasn't moved. Submenu clicks used to be
  // silent no-ops, which trained users to click them twice, and that second
  // click would now fire whatever entry took the spot. Ignore row clicks for
  // a beat after each level change; a deliberate follow-up click is slower.
  property bool menuLevelSettling: false

  Component {
    id: submenuOpenerComponent
    QsMenuOpener {}
  }

  Timer {
    id: menuLevelSettleTimer
    interval: 250
    onTriggered: root.menuLevelSettling = false
  }

  function settleMenuLevel() {
    menuLevelSettling = true
    menuLevelSettleTimer.restart()
  }

  function resetTrayMenu() {
    menuLevelSettling = false
    menuLevelSettleTimer.stop()
    // Flickable keeps its offset across a model swap whenever the new content
    // is still tall enough to hold it, so a menu dismissed while scrolled
    // would otherwise reopen part-way down with its first entries off screen.
    // The cursor starts unlit again, as on any open.
    if (trayMenuPopup.bodyItem)
      trayMenuPopup.bodyItem.reset()
    // Clear the reactive stack before tearing anything down, so no binding can
    // read a partially-destroyed opener while this runs. Then destroy deepest
    // first: an inner opener's menu entry is owned by its parent's children
    // model, so destroying a parent first would invalidate an entry a still-
    // live child opener references.
    var openers = submenuStack
    submenuStack = []
    for (var i = openers.length - 1; i >= 0; i--)
      openers[i].opener.destroy()
  }

  function clearTrayMenu() {
    reanchorAfterLayout.stop()
    resetTrayMenu()
    activeTrayItem = null
    activeTrayAnchor = null
  }

  function enterSubmenu(entry, title) {
    var opener = submenuOpenerComponent.createObject(root, {
      menu: entry
    })
    if (!opener)
      return
    var stack = submenuStack.slice()
    stack.push({
      opener: opener,
      title: title
    })
    submenuStack = stack
    settleMenuLevel()
  }

  function leaveSubmenu() {
    if (submenuStack.length === 0)
      return
    var stack = submenuStack.slice()
    var top = stack.pop()
    submenuStack = stack
    top.opener.destroy()
    settleMenuLevel()
  }

  function close() {
    trayMenuOpen = false
    if (!trayMenuPopup.visible)
      clearTrayMenu()
  }

  // An app that quits or turns passive takes its icon with it. Close its
  // menu too, instead of leaving the card open on the gone app's entries,
  // anchored to the whole tray and without the open-panel mark.
  onTrayItemsChanged: if (trayMenuOpen && trayItems.indexOf(activeTrayItem) < 0)
    close()

  function hideTooltipFor(target) {
    if (hostBar && target && typeof hostBar.hideTooltip === "function")
      hostBar.hideTooltip(target)
  }

  function syncActiveMenuAnchor() {
    var next = trayMenuOpen ? activeTrayAnchor : null
    if (menuTooltipSuppressedAnchor === next)
      return
    if (menuTooltipSuppressedAnchor)
      menuTooltipSuppressedAnchor.menuOpen = false
    menuTooltipSuppressedAnchor = next
    if (next)
      next.menuOpen = true
  }

  onTrayMenuOpenChanged: syncActiveMenuAnchor()
  onActiveTrayAnchorChanged: syncActiveMenuAnchor()

  // An app without a DBusMenu has no menu to open. Quickshell's
  // item.display() only logs "No menu present" for it and never calls the
  // app's ContextMenu method, so right-click does nothing there.
  function openTrayMenu(item, anchorItem) {
    if (!item || !item.menu)
      return

    // Reset before switching items: trayMenuOpener.menu binds to
    // activeTrayItem.menu, so assigning a new item invalidates the old root's
    // children immediately, before any nested opener referencing them would
    // otherwise get torn down.
    var shown = trayMenuPopup.visible
    resetTrayMenu()
    activeTrayItem = item
    activeTrayAnchor = anchorItem
    trayMenuOpen = true
    hideTooltipFor(anchorItem)
    // A card that is still shown (open, or fading out after a close) is not
    // anchored again as it opens, so give it the new icon's place.
    if (shown)
      Qt.callLater(reanchorTrayMenu)
    focusTrayMenu()
  }

  // The card computes its place from its icon only when it is anchored.
  function reanchorTrayMenu() {
    trayMenuPopup.anchor.updateAnchor()
  }

  // Keys reach the menu once the focus grab hands the card keyboard focus.
  function focusTrayMenu() {
    var menu = trayMenuPopup.ensureBody()
    if (menu && trayMenuOpen)
      menu.forceActiveFocus()
  }

  // The tray's icon delegates, in bar order.
  function trayAnchor(index) {
    return trayIcons.itemAt(index)
  }

  // Tab/Shift-Tab in a menu: open the next/previous app's menu. The host's
  // panel order skips the tray (it has no panel of its own), so this is
  // the adjacent panel a menu can switch to.
  function switchTrayMenu(direction) {
    var current = trayItems.indexOf(activeTrayItem)
    var hasMenu = trayItems.map(function (item) {
      return !!item.menu
    })
    var next = TrayModel.adjacentMenu(hasMenu, current, direction)
    if (next < 0 || !trayAnchor(next))
      return false
    openTrayMenu(trayItems[next], trayAnchor(next))
    return true
  }

  // An app's icon can name a file: an absolute IconName, or a name the icon
  // theme lacks, which Quickshell then opens in the app's IconThemePath.
  // Quickshell 0.3.2 opens that file on the UI thread as the icon loads, and
  // a FIFO there blocks the whole shell. So the bar takes what the menu
  // takes (TrayModel.menuIcon), in-memory images and names the icon theme
  // has, and a file named by its absolute path only when root alone can
  // change it and what Qt may open beside it. A check outside the shell
  // (checkIconFiles, TrayModel.iconFileSafe) must find a regular file of at
  // most TrayModel.ICON_FILE_BYTES, owned by root and writable by no one
  // else, every folder above it up to "/" owned by root and writable by no
  // one else, no symlink on the way, and the same for each @Nx name that Qt
  // also opens on a scaled screen. The type of the file alone is not
  // enough: Qt also opens what lies beside it or what it names
  // (<path>.<format> after a failed open, an SVG's <image>), and an app can
  // replace a file it owns after the check. When root alone can change the
  // file and its folders, each of those needs root. Packaged icons such as
  // WARP's under /usr/lib/warp pass; a file under $HOME or /tmp keeps the
  // empty slot. Until the answer comes, and for a file that fails, the slot
  // is empty and still takes clicks. A name only the app's icon directory
  // has stays empty: for a name without a suffix, the usual kind there, Qt
  // tries the name with each image format's suffix, so the file it opens
  // can't be named beforehand. Not covered: a root-owned file that names a
  // file elsewhere that a user can change (an SVG whose <image> points into
  // /tmp), and the decoded size of a root-owned image; and for an app that
  // sets an overlay icon, Quickshell hands over its in-memory URL but makes
  // the image from IconName and OverlayIconName, which the tray cannot see.
  // The check and the filter can go once Quickshell opens only regular
  // files, without blocking.
  function trayIconSource(icon) {
    var file = TrayModel.iconFile(icon)
    if (file !== "")
      return iconFileAnswers[file] === true ? "image://icon/" + file : ""
    return TrayModel.menuIcon(icon, function (name) {
      return Quickshell.hasThemeIcon(name)
    })
  }

  // Hyprland's mapped windows, for apps that hide to the tray (TrayModel.appWindow).
  // The class comes from the live Wayland toplevel, as in the stock dock:
  // lastIpcObject is only filled by a full refresh, so a window mapped since
  // then (Spotify shown from the tray) has none yet.
  function openWindows() {
    var list = Hyprland.toplevels ? Hyprland.toplevels.values : []
    var out = []
    for (var i = 0; i < list.length; i++) {
      var toplevel = list[i].wayland
      var ipc = list[i].lastIpcObject
      out.push({
        wmClass: String((toplevel && toplevel.appId) || (ipc && ipc["class"]) || ""),
        address: String(list[i].address || ""),
        // 0 is the window you are in, 1 the one before it.
        focusOrder: Number(ipc && ipc.focusHistoryID !== undefined ? ipc.focusHistoryID : 9999)
      })
    }
    return out
  }

  // Bring back the window of an app that hides to the tray: focus it when it
  // is mapped, else trigger the app's own "show" menu entry. False when
  // neither is there, so the caller can fall back to Activate.
  function showAppWindow(app, menuEntries) {
    var win = TrayModel.appWindow(app, openWindows())
    if (win) {
      Hyprland.dispatch('hl.dsp.focus({ window = "address:' + win.address + '" })')
      return true
    }
    var entries = menuEntries || []
    var index = TrayModel.showWindowEntry(app, entries)
    if (index < 0)
      return false
    entries[index].triggered()
    return true
  }

  // Bounded: the host sizes its tooltip popup to the app's text.
  function trayTooltip(item) {
    return FoamyText.tooltip(TrayModel.tooltipText(item))
  }

  // The 4.5 host only creates section delegates while their parent is visible.
  // Count configured entries too, so an icon-free tray can bootstrap its children.
  visible: trayItems.length > 0 || sectionCount > 0 || sectionExtent > 0
  implicitWidth: root.vertical ? root.barSize : trayItems.length * trayItemExtent + sectionExtent
  implicitHeight: root.vertical ? trayItems.length * trayItemExtent + sectionExtent : root.barSize

  Item {
    id: sectionArea
    // An empty section needs a drop target while dragging. Otherwise it takes
    // no space. Allow for the host's half-bar-size drop inset at both ends.
    // Children determine size, avoiding a parent/child size loop.
    implicitWidth: root.vertical ? (childrenRect.height > 0 || root.sectionDragActive ? root.barSize : 0) : Math.max(childrenRect.width, root.sectionDragActive ? root.barSize * 2 : 0)
    implicitHeight: root.vertical ? Math.max(childrenRect.height, root.sectionDragActive ? root.barSize * 2 : 0) : (childrenRect.width > 0 || root.sectionDragActive ? root.barSize : 0)
    x: root.vertical || root.sectionAtStart ? 0 : root.trayItems.length * root.trayItemExtent
    y: !root.vertical || root.sectionAtStart ? 0 : root.trayItems.length * root.trayItemExtent
  }

  Repeater {
    id: trayIcons
    model: root.trayItems
    // trayItems is a new array whenever any app's status changes, so the
    // Repeater replaces every icon, and the old icon the menu was anchored
    // to is gone. Anchor the menu to its app's new icon.
    onItemAdded: function (index, item) {
      if (!root.activeTrayItem || root.trayItems[index] !== root.activeTrayItem)
        return
      root.activeTrayAnchor = item
    }
    onItemRemoved: function (index, item) {
      if (item === root.menuTooltipSuppressedAnchor)
        root.menuTooltipSuppressedAnchor = null
    }
    TrayItem {
      required property int index
      x: root.vertical ? (root.barSize - width) / 2 : index * root.trayItemExtent + (root.sectionAtStart ? root.sectionExtent : 0)
      y: root.vertical ? index * root.trayItemExtent + (root.sectionAtStart ? root.sectionExtent : 0) : (root.barSize - height) / 2
    }
  }

  // The open menu's icon and each item it lies in, as "x y" pairs. The card
  // and the bar's mark take their place from the icon only when they are
  // anchored, but the icon moves when an app or a widget in the tray's
  // section comes, goes or resizes, and with the tray when a widget beside
  // it does. Reading x and y up the parent chain makes this change with
  // every such move, also one inside the tray that leaves the icon where it
  // was on the screen: the bar draws the mark in the tray's own slot.
  readonly property string activeTrayAnchorPlace: {
    var place = []
    var item = activeTrayAnchor
    while (item) {
      place.push(item.x, item.y)
      item = item.parent
    }
    return place.join(" ")
  }
  onActiveTrayAnchorPlaceChanged: if (trayMenuOpen)
    reanchorAfterLayout.restart()

  // The bar's layout pass of the next frame can move the icon again (the
  // tray's slot after its icons), so anchor the card and the bar's mark
  // again on the second frame after the last move.
  FrameAnimation {
    id: reanchorAfterLayout
    onTriggered: {
      if (currentFrame < 2)
        return
      stop()
      if (!root.trayMenuOpen)
        return
      root.reanchorTrayMenu()
      root.markReleased = true
      root.markReleased = false
    }
  }

  QsMenuOpener {
    id: trayMenuOpener
    menu: root.activeTrayItem ? root.activeTrayItem.menu : null
  }

  FoamyPopupCard {
    id: trayMenuPopup
    anchorItem: root.activeTrayAnchor || root
    owner: root
    bar: root.bar
    open: root.trayMenuOpen
    // The card fades out after `open` drops (it stays visible until the
    // fade ends), so resetting on "open" would swap a live submenu for the
    // root menu mid-fade: a visible flash, and a resize/reposition if the
    // two have different geometry. Wait for the fade to actually finish.
    // Switching to a different tray item still resets immediately, from
    // openTrayMenu() itself.
    onVisibleChanged: if (!visible && !root.trayMenuOpen)
      root.clearTrayMenu()
    // Ordinary tray menus may use the available screen height (the card caps
    // itself there), so Steam doesn't scroll when every row fits.
    onOpenChanged: if (open)
      Qt.callLater(root.focusTrayMenu)

    body: Component {
      TrayMenu {
        entries: root.currentChildren ? root.currentChildren.values : []
        depth: root.submenuDepth
        title: root.currentTitle
        appTitle: root.activeTrayItem ? String(root.activeTrayItem.title || root.activeTrayItem.id || "") : ""
        pointerSettling: root.menuLevelSettling
        onBack: root.leaveSubmenu()
        onEnter: function (entry, title) {
          root.enterSubmenu(entry, title)
        }
        onTrigger: function (entry) {
          entry.triggered()
          root.close()
        }
        onDismiss: root.close()
        onSwitchMenu: function (direction) {
          root.switchTrayMenu(direction)
        }
      }
    }
  }

  // Recolor symbolic icons and known monochrome app assets, preserving their
  // status-specific shapes while keeping them visible on either theme.
  component TrayIcon: Item {
    id: trayIconRoot
    required property var icon
    property bool monochrome: false
    property bool attention: false
    readonly property bool recolor: monochrome || TrayModel.iconIsSymbolic(icon)
    readonly property bool recolorWithEffect: recolor && GraphicsInfo.api !== GraphicsInfo.Software

    Image {
      id: trayIconImage
      anchors.fill: parent
      fillMode: Image.PreserveAspectFit
      // Decode at physical pixels: IconImage uses the logical size,
      // which leaves PNG icons upscaled and blurry on HiDPI displays.
      sourceSize.width: Math.round(Math.min(width, height) * Screen.devicePixelRatio)
      sourceSize.height: Math.round(Math.min(width, height) * Screen.devicePixelRatio)
      source: root.trayIconSource(trayIconRoot.icon)
      // Kept as a hidden layer only when MultiEffect can sample and draw it;
      // the software renderer draws nothing for MultiEffect.
      visible: !trayIconRoot.recolorWithEffect
      layer.enabled: trayIconRoot.recolorWithEffect
    }

    MultiEffect {
      anchors.fill: trayIconImage
      source: trayIconImage
      visible: trayIconRoot.recolorWithEffect
      colorization: 1.0
      colorizationColor: root.foreground
    }

    Rectangle {
      visible: trayIconRoot.attention
      anchors.top: parent.top
      anchors.right: parent.right
      width: parent.width / 3
      height: width
      radius: width / 2
      color: Commons.Color.urgent
    }
  }

  component TrayItem: Item {
    id: trayItemRoot

    required property var modelData
    property bool menuOpen: false
    readonly property string connectionIcon: TrayModel.warpConnectionIcon(modelData)
    // Special cases are matched by the item's id or title (TrayModel.js),
    // never by its tooltip.
    readonly property string replacementGlyph: TrayModel.replacementGlyph(modelData, root.setting("glyphs", null))
    readonly property bool useReplacementGlyph: replacementGlyph !== ""
    readonly property bool primaryClickOpensMenu: TrayModel.primaryClickOpensMenu(modelData)
    // Apps that hide to the tray and ignore Activate (Spotify).
    readonly property var windowApp: TrayModel.windowApp(modelData)

    // trayItems already leaves passive items out.
    implicitWidth: root.trayItemExtent
    implicitHeight: root.trayItemExtent

    function displayMenu() {
      root.openTrayMenu(trayItemRoot.modelData, trayItemRoot)
    }

    function primaryClick() {
      if (primaryClickOpensMenu)
        displayMenu()
      else if (!windowApp || !root.showAppWindow(windowApp, windowAppEntries))
        modelData.activate()
    }

    // Kept open so the "show" entry is already loaded when the icon is clicked.
    readonly property var windowAppEntries: windowAppMenu.children ? windowAppMenu.children.values : []
    QsMenuOpener {
      id: windowAppMenu
      menu: trayItemRoot.windowApp ? trayItemRoot.modelData.menu : null
    }

    TrayIcon {
      anchors.centerIn: parent
      visible: !trayItemRoot.useReplacementGlyph
      width: Style.space(12)
      height: Style.space(12)
      // A hidden Image still loads its source, and opening a file the app
      // names can stall the shell. An app drawn as a glyph never shows its
      // icon, so it gets none.
      icon: trayItemRoot.useReplacementGlyph ? "" : trayItemRoot.connectionIcon
      attention: trayItemRoot.connectionIcon !== String(trayItemRoot.modelData.icon || "")
      // WARP ships white PNGs without a symbolic icon name.
      monochrome: TrayModel.monochrome(trayItemRoot.modelData)
    }

    OpticalGlyph {
      anchors.centerIn: parent
      visible: trayItemRoot.useReplacementGlyph
      width: Style.bar.iconCanvas
      height: Style.bar.iconCanvas
      text: trayItemRoot.replacementGlyph
      fontFamily: root.fontFamily
      fontSize: Style.font.body
      color: root.foreground
    }

    MouseArea {
      id: mouseArea
      anchors.fill: parent
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: if (root.bar)
        root.bar.showTooltip(trayItemRoot, root.trayTooltip(modelData))
      onExited: if (root.bar)
        root.bar.hideTooltip(trayItemRoot)
      onPressed: function (mouse) {
        if (mouse.button === Qt.RightButton) {
          trayItemRoot.displayMenu()
          mouse.accepted = true
        }
      }
      onClicked: function (mouse) {
        // Configured menu launchers use the same surface on left and right click.
        if (mouse.button === Qt.RightButton) {
          mouse.accepted = true
        } else if (mouse.button === Qt.MiddleButton) {
          trayItemRoot.modelData.secondaryActivate()
        } else {
          trayItemRoot.primaryClick()
        }
      }
      onWheel: function (wheel) {
        trayItemRoot.modelData.scroll(wheel.angleDelta.y, false)
      }
    }

    readonly property bool tooltipHovered: visible && opacity > 0 && mouseArea.containsMouse && !menuOpen
  }
}

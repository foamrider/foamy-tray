pragma ComponentBehavior: Bound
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

  // Every monitor uses the same SNI objects. The first visible widget owns
  // the reads, including those requested by peers with different overrides.
  readonly property var pixmapWidgets: hostBar ? hostBar.moduleWidgets(moduleName).filter(widget => widget.visible) : []
  readonly property var pixmapHost: pixmapWidgets.length ? pixmapWidgets[0] : null
  readonly property TrayPixmaps pixmaps: pixmapReader.item as TrayPixmaps
  Loader {
    id: pixmapReader
    active: root.pixmapHost === root
    sourceComponent: TrayPixmaps {
      widgets: root.pixmapWidgets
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
    if (submenuDepth >= TrayModel.MENU_DEPTH_MAX)
      return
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
    cancelAppMenus()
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

  // Right-click: the app's exported DBusMenu in the card, or, for an app
  // that exports none and draws its own (a Windows app under Wine), the
  // bounded lookup helper. Quickshell can only show DBusMenus: its item.display()
  // only logs "No menu present" and never calls the app's ContextMenu.
  function openContextMenu(item, anchorItem) {
    if (!item)
      return
    if (item.hasMenu)
      openTrayMenu(item, anchorItem)
    else
      askAppMenu(item, anchorItem)
  }

  // The timeout also owns any short-lived pointer query started by the helper.
  readonly property string appMenuPath: decodeURIComponent(Qt.resolvedUrl("app-menu.py").toString().replace(/^file:\/\//, ""))
  property int contextMenuDeadline: 10000
  // Keep the clicked QObject and the Id it advertised at click time together.
  property var requestedMenu: null
  readonly property bool requestedMenuValid: ownsAppMenu(requestedMenu)
  onRequestedMenuValidChanged: if (requestedMenu && !requestedMenuValid)
    cancelAppMenu()
  readonly property bool contextMenuRunning: requestedMenu !== null || contextMenuHelper.request !== null
  readonly property var trayWidgets: hostBar ? hostBar.moduleWidgets(moduleName) : [root]

  function ownsAppMenu(request) {
    if (!request || !request.item || request.item.status === Status.Passive || request.item.id !== request.id)
      return false
    if (SystemTray.items.rowCount() > 64)
      return false
    const registered = SystemTray.items.values
    return registered.indexOf(request.item) >= 0 && !registered.some(peer => peer !== request.item && peer.id === request.id)
  }

  function cancelAppMenus() {
    for (const widget of trayWidgets)
      widget.cancelAppMenu()
  }

  function cancelAppMenu() {
    const active = requestedMenu && contextMenuHelper.request === requestedMenu
    requestedMenu = null
    // HUP retires the entire lookup group when another action takes ownership.
    if (active && contextMenuHelper.running)
      contextMenuHelper.signal(1)
  }

  function askAppMenu(item, anchorItem) {
    const id = TrayModel.itemId(item)
    if (id && trayWidgets.some(widget => widget.requestedMenu && widget.requestedMenu.item === item && widget.requestedMenu.id === id))
      return
    // Release every bar's obsolete lookup before the pointer changes owner.
    close()
    if (anchorItem)
      anchorItem.menuError = ""
    if (!id) {
      if (anchorItem)
        anchorItem.showMenuError(FoamyI18n.t("Could not identify this app’s menu."))
      console.warn("foamy.tray: not asking for a context menu: the tray item's Id is empty, too long or has control characters")
      return
    }
    const request = {
      item: item,
      id: id,
      anchor: anchorItem
    }
    if (!ownsAppMenu(request)) {
      if (anchorItem && item.status !== Status.Passive)
        anchorItem.showMenuError(SystemTray.items.rowCount() > 64 ? FoamyI18n.t("This menu is unavailable with more than 64 registered tray items.") : FoamyI18n.t("Could not identify this app’s menu."))
      return
    }
    hideTooltipFor(anchorItem)
    requestedMenu = request
    startAppMenu()
  }

  function startAppMenu() {
    if (!ownsAppMenu(requestedMenu) || contextMenuHelper.request)
      return
    contextMenuHelper.request = requestedMenu
    // Keep glibc's thread arenas within the helper's address-space limit.
    contextMenuHelper.command = ["/usr/bin/timeout", "--kill-after=2s", String(contextMenuDeadline / 1000) + "s", "/usr/bin/env", "MALLOC_ARENA_MAX=1", "/usr/bin/python3", "-I", root.appMenuPath, requestedMenu.id]
    contextMenuHelper.running = true
  }

  Process {
    id: contextMenuHelper
    property var request: null

    function finish(completed, error) {
      if (!completed || request !== completed)
        return
      if (root.requestedMenu === completed) {
        if (error) {
          if (completed.anchor)
            completed.anchor.showMenuError(FoamyI18n.t("Could not open this app’s menu."))
          console.warn("foamy.tray: context menu helper failed (" + error + ")")
        }
        root.requestedMenu = null
      }
      request = null
      if (root.requestedMenu)
        Qt.callLater(root.startAppMenu)
    }

    stdinEnabled: true
    stdout: SplitParser {
      onRead: line => {
        // The helper has pinned its destination. QML exposes no bus owner or
        // path: a replacement already resolved while its model change is still
        // undelivered here cannot be distinguished from the original.
        if (line === "ready" && contextMenuHelper.request === root.requestedMenu && root.ownsAppMenu(root.requestedMenu))
          contextMenuHelper.write("open\n")
      }
    }
    onStarted: if (request !== root.requestedMenu)
      signal(1)
    // FailedToStart only emits runningChanged. Let exited supply the actual
    // result first, and ignore late completion for an already settled request.
    onRunningChanged: if (!running && request)
      Qt.callLater(finish, request, "failed to start")
    onExited: function (exitCode, exitStatus) {
      finish(request, exitCode !== 0 || exitStatus !== 0 ? "exit " + exitCode + ", status " + exitStatus : "")
    }
  }

  Component.onDestruction: cancelAppMenu()

  // The card for an app's DBusMenu (right-click, Tab, and the apps whose
  // left-click opens their menu). Nothing opens without a menu handle.
  function openTrayMenu(item, anchorItem) {
    cancelAppMenus()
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
  function showAppWindow(app, model) {
    var win = TrayModel.appWindow(app, openWindows())
    if (win) {
      Hyprland.dispatch('hl.dsp.focus({ window = "address:' + win.address + '" })')
      return true
    }
    const entry = showWindowAction(app, model)
    if (!entry)
      return false
    entry.triggered()
    return true
  }

  function showWindowAction(app, model) {
    return model ? TrayModel.showWindowEntry(app, model.rowCount(), row => model.data(model.index(row, 0), Qt.UserRole)) : null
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
      if (item === root.activeTrayAnchor)
        root.activeTrayAnchor = null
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
        entryModel: root.currentChildren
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
    required property string icon
    readonly property bool failed: trayIconImage.status === Image.Error
    property bool monochrome: false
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
      source: trayIconRoot.icon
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
  }

  component TrayItem: Item {
    id: trayItemRoot

    required property var modelData
    property bool menuOpen: false
    property string menuError: ""

    function tooltipText() {
      return menuError || root.trayTooltip(modelData)
    }

    function showMenuError(message) {
      menuError = message
      if (tooltipHovered && root.hostBar)
        root.hostBar.showTooltip(trayItemRoot, tooltipText())
    }
    readonly property string warpState: TrayModel.warpState(modelData)
    // Special cases are matched by the item's id or title (TrayModel.js),
    // never by its tooltip.
    readonly property string replacementGlyph: TrayModel.customGlyph(trayItemRoot.modelData, root.setting("glyphs", null))
    readonly property string iconSource: replacementGlyph ? "" : TrayModel.warpArtwork(warpState) || (root.pixmapHost?.pixmaps?.imageFor(trayItemRoot.modelData) ?? "") || TrayModel.iconSource(trayItemRoot.modelData.icon, name => Quickshell.hasThemeIcon(name), trayItemRoot.modelData.id)
    readonly property string displayGlyph: replacementGlyph || (iconSource && !(warpState && trayImage.failed) ? "" : TrayModel.fallbackGlyph(trayItemRoot.modelData))
    readonly property bool primaryClickOpensMenu: TrayModel.primaryClickOpensMenu(modelData)
    // Apps that hide to the tray and ignore Activate (Spotify).
    readonly property var windowApp: TrayModel.windowApp(modelData)

    // trayItems already leaves passive items out.
    implicitWidth: root.trayItemExtent
    implicitHeight: root.trayItemExtent

    function primaryClick() {
      if (primaryClickOpensMenu) {
        root.openContextMenu(modelData, trayItemRoot)
        return
      }
      root.cancelAppMenus()
      if (!windowApp || !root.showAppWindow(windowApp, windowAppMenuModel))
        modelData.activate()
    }

    // Kept open so the "show" entry is already loaded when the icon is clicked.
    readonly property var windowAppMenuModel: windowAppMenu.children
    QsMenuOpener {
      id: windowAppMenu
      menu: trayItemRoot.windowApp ? trayItemRoot.modelData.menu : null
    }

    // The software renderer draws both PNGs directly. Keep the white cloud
    // and the disconnected icon's gray body readable on light or clear bars.
    Rectangle {
      anchors.fill: trayImage
      anchors.margins: -Style.space(1)
      radius: Style.space(3)
      visible: trayItemRoot.warpState !== "" && trayImage.visible && GraphicsInfo.api === GraphicsInfo.Software
      readonly property color surface: root.hostBar ? root.hostBar.background : Commons.Color.background
      // Cap the backing at #2b2b2b (or a darker theme shade) so even the
      // package's #797979 body has at least 3:1 contrast.
      color: Qt.hsva(surface.hsvHue, surface.hsvSaturation, Math.min(surface.hsvValue, 0.17), 1)
    }

    TrayIcon {
      id: trayImage
      anchors.centerIn: parent
      visible: trayItemRoot.displayGlyph === ""
      width: Style.space(12)
      height: Style.space(12)
      monochrome: TrayModel.appKind(trayItemRoot.modelData) === "warp"
      icon: trayItemRoot.iconSource
    }

    OpticalGlyph {
      id: itemGlyph
      anchors.centerIn: parent
      visible: trayItemRoot.displayGlyph !== ""
      width: Style.bar.iconCanvas
      height: Style.bar.iconCanvas
      text: trayItemRoot.displayGlyph
      fontFamily: root.fontFamily
      fontSize: Style.font.body
      paintedSize: trayItemRoot.warpState && !trayItemRoot.replacementGlyph ? width : 0
      color: root.foreground
    }

    // A short minus below the cloud marks an offline connection at bar size.
    Rectangle {
      objectName: "warpOfflineMark"
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.verticalCenter
      anchors.topMargin: Style.space(4)
      width: Style.space(5)
      height: Style.space(2)
      radius: height / 2
      color: itemGlyph.color
      visible: trayImage.failed && !trayItemRoot.replacementGlyph && trayItemRoot.warpState.endsWith("disconnected")
    }

    Rectangle {
      objectName: "warpAttentionDot"
      anchors.right: parent.horizontalCenter
      anchors.rightMargin: -Style.space(6)
      anchors.bottom: parent.verticalCenter
      anchors.bottomMargin: Style.space(2)
      width: Style.space(4)
      height: width
      radius: width / 2
      color: Commons.Color.urgent
      visible: !trayItemRoot.replacementGlyph && (trayItemRoot.warpState === "attention" || trayItemRoot.warpState === "attention_disconnected")
    }

    MouseArea {
      id: mouseArea
      anchors.fill: parent
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: if (root.bar)
        root.hostBar.showTooltip(trayItemRoot, trayItemRoot.tooltipText())
      onExited: {
        trayItemRoot.menuError = ""
        root.hideTooltipFor(trayItemRoot)
      }
      onPressed: function (mouse) {
        if (mouse.button === Qt.RightButton) {
          root.openContextMenu(trayItemRoot.modelData, trayItemRoot)
          mouse.accepted = true
        }
      }
      onClicked: function (mouse) {
        // Configured menu launchers use the same surface on left and right click.
        if (mouse.button === Qt.RightButton) {
          mouse.accepted = true
        } else if (mouse.button === Qt.MiddleButton) {
          root.cancelAppMenus()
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

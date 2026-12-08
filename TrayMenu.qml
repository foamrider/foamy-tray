pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import Quickshell
import qs.Commons
import qs.Ui
import "kit"
import "TrayModel.js" as TrayModel

// One level of an app's tray menu, the body of the tray's FoamyPopupCard.
// Single cursor (FoamyCursor): Up/Down (j/k) move, Right (l) opens a
// submenu, Left (h) goes back, Enter/Space activate, Esc goes back one
// level and closes at the top, Tab/Shift-Tab open the next/previous app's
// menu. Pointer hover moves the same cursor, so only one row is lit.
//
// The menu entries (QsMenuEntry, or plain objects in the preview) and the
// level state belong to Tray.qml; this file only draws them and reports
// what the user asked for through the signals below.
PanelKeyCatcher {
  id: menu

  // QsMenuEntry-like objects: text, icon, isSeparator, enabled, hasChildren,
  // buttonType, checkState.
  property ObjectModel entryModel: null
  property var previewEntries: []
  property int pageSize: TrayModel.MENU_PAGE_MAX
  property var page: ({
      index: 0,
      count: 0,
      entries: []
    })
  readonly property var entries: page.entries
  property int depth: 0
  // The submenu's own title, shown in the pinned back row.
  property string title: ""
  // The app's title; a root entry that only repeats it is hidden.
  property string appTitle: ""
  // Ignore pointer clicks right after a level change (see Tray.qml).
  property bool pointerSettling: false

  readonly property bool atRoot: depth === 0
  readonly property string headerTitle: TrayModel.menuLabel(title)
  readonly property var hidden: TrayModel.hiddenRows(entries, atRoot && page.index === 0, appTitle)
  readonly property bool atDepthLimit: depth >= TrayModel.MENU_DEPTH_MAX
  readonly property bool hasBlockedChildren: atDepthLimit && entries.some(entry => entry.hasChildren)
  readonly property var stops: {
    const available = TrayModel.cursorStops(entries, hidden)
    return hasBlockedChildren ? available.filter(i => !entries[i].hasChildren) : available
  }
  // Inside a submenu, cursor stop 0 is the pinned back row.
  readonly property int backStops: atRoot ? 0 : 1
  readonly property int rowStops: stops.length + backStops
  readonly property int previousStop: page.index > 0 ? rowStops : -1
  readonly property int nextStop: page.index + 1 < page.count ? rowStops + (previousStop >= 0 ? 1 : 0) : -1
  readonly property var cursorTargets: {
    const targets = stops.map(row => entries[row])
    if (!atRoot)
      targets.unshift("back")
    if (previousStop >= 0)
      targets.push("previous")
    if (nextStop >= 0)
      targets.push("next")
    return targets
  }
  onCursorTargetsChanged: menuCursor.replaceTargets(cursorTargets)
  readonly property alias cursor: menuCursor
  readonly property alias flick: flick
  property bool keyboardLevelChange: false

  signal back
  signal enter(var entry, string title)
  signal trigger(var entry)
  signal dismiss
  signal switchMenu(int direction)

  implicitWidth: FoamyStyle.menuWidth
  implicitHeight: header.shownHeight + list.implicitHeight + footer.implicitHeight

  FoamyCursor {
    id: menuCursor
    property var targets: []
    count: targets.length

    function replaceTargets(updated) {
      // Capture the old entry before changing count can clamp its index.
      const selected = targets[index]
      targets = updated
      const next = selected == null ? -1 : targets.indexOf(selected)
      if (next < 0)
        reset()
      else {
        index = next
        if (byKeys)
          Qt.callLater(menu.reveal)
      }
    }
  }

  // Rebuilding the rows can deliver hover to a different delegate under a
  // stationary pointer. Only actual pointer movement takes over the cursor.
  HoverHandler {
    property point lastPosition: Qt.point(-1, -1)
    onPointChanged: {
      const at = point.scenePosition
      if (at.x === lastPosition.x && at.y === lastPosition.y)
        return
      lastPosition = at
      const inside = item => item.visible && item.contains(item.mapFromItem(menu, point.position))
      if (inside(backRow))
        menu.cursor.hover(0)
      else if (inside(previousButton))
        menu.cursor.hover(menu.previousStop)
      else if (inside(nextButton))
        menu.cursor.hover(menu.nextStop)
      else if (inside(flick)) {
        const pos = list.mapFromItem(menu, point.position)
        const row = list.childAt(pos.x, pos.y) as MenuRow
        if (row)
          menu.cursor.hover(row.stop)
      }
    }
  }

  // ObjectModel.values exposes the whole native list. Read only this page
  // through the model's QObject role, before computing cursor stops or rows.
  function loadPage(requested) {
    const size = Math.max(1, Math.min(TrayModel.MENU_PAGE_MAX, pageSize))
    const total = entryModel ? entryModel.rowCount() : previewEntries.length
    const count = Math.ceil(total / size)
    const index = Math.max(0, Math.min(requested, count - 1))
    const end = Math.min(total, (index + 1) * size)
    const items = []
    for (let row = index * size; row < end; row++)
      items.push(entryModel ? entryModel.data(entryModel.index(row, 0), Qt.UserRole) : previewEntries[row])
    page = {
      index: index,
      count: count,
      entries: items
    }
  }

  onEntryModelChanged: loadPage(0)
  onPreviewEntriesChanged: loadPage(0)
  onPageSizeChanged: loadPage(0)
  Connections {
    target: menu.entryModel
    function onValuesChanged() {
      // A live update can move the keyboard selection to another page.
      const selected = menu.cursor.byKeys ? menu.cursor.targets[menu.cursor.index] : null
      const row = selected && typeof selected === "object" ? menu.entryModel.indexOf(selected) : -1
      const size = Math.max(1, Math.min(TrayModel.MENU_PAGE_MAX, menu.pageSize))
      menu.loadPage(row < 0 ? menu.page.index : Math.floor(row / size))
    }
  }

  function changePage(direction, byKeys) {
    wheel.scrollTo(0, false)
    loadPage(page.index + direction)
    menu.cursor.reset()
    if (byKeys) {
      menu.cursor.byKeys = true
      menu.cursor.index = stops.length ? backStops : (nextStop >= 0 ? nextStop : previousStop)
    }
  }

  function stopFor(row) {
    var i = stops.indexOf(row)
    return i < 0 ? -1 : i + backStops
  }

  function entryAt(stop) {
    if (stop < backStops || stop >= cursor.count)
      return null
    return stop < rowStops ? entries[stops[stop - backStops]] : null
  }

  // Whether it changed the level (a submenu or the way back).
  function activate(stop, byKeys) {
    if (stop < 0)
      return false
    if (stop === previousStop || stop === nextStop) {
      changePage(stop === previousStop ? -1 : 1, byKeys)
      return false
    }
    if (stop < backStops) {
      goBack()
      return true
    }
    var entry = entryAt(stop)
    if (!entry)
      return false
    if (entry.hasChildren) {
      goInto(entry)
      return true
    }
    trigger(entry)
    return false
  }

  // Reset the scroll before the model swap: the swap destroys the row
  // delegates synchronously, so nothing may run on them afterwards.
  function goInto(entry) {
    wheel.scrollTo(0, false)
    enter(entry, TrayModel.menuLabel(entry.text))
  }

  function goBack() {
    if (atRoot)
      return
    wheel.scrollTo(0, false)
    back()
  }

  function reset() {
    if (page.index)
      loadPage(0)
    keyboardLevelChange = false
    cursor.reset()
    wheel.scrollTo(0, false)
  }

  // Keep the keyboard cursor's row inside the scrolled list.
  function reveal() {
    var entry = cursor.index - backStops
    if (entry < 0 || entry >= stops.length)
      return
    // A reordered delegate can still have its old position until the next layout.
    list.forceLayout()
    var row = rows.itemAt(stops[entry])
    if (!row)
      return
    if (row.y < flick.contentY)
      flick.contentY = row.y
    else if (row.y + row.height > flick.contentY + flick.height)
      flick.contentY = Math.min(flick.contentHeight - flick.height, row.y + row.height - flick.height)
  }

  onMoveRequested: function (dx, dy) {
    if (dy !== 0) {
      cursor.move(dy)
      reveal()
      return
    }
    keyboardLevelChange = true
    if (dx > 0) {
      var entry = entryAt(cursor.index)
      if (entry && entry.hasChildren)
        goInto(entry)
      else
        keyboardLevelChange = false
    } else if (!atRoot) {
      goBack()
    } else {
      keyboardLevelChange = false
    }
  }
  // Only a level change Enter made is the keys': with no lit row, the
  // flag would light the next level the pointer opens.
  onActivateRequested: {
    keyboardLevelChange = true
    if (!activate(cursor.index, true))
      keyboardLevelChange = false
  }
  onCloseRequested: {
    if (atRoot) {
      dismiss()
      return
    }
    keyboardLevelChange = true
    goBack()
  }
  onTabRequested: function (direction) {
    menu.switchMenu(direction)
  }

  // A level reached from the keyboard starts with its first entry lit; one
  // reached by pointer waits for the pointer, as on open.
  onDepthChanged: Qt.callLater(function () {
    if (menu.keyboardLevelChange && cursor.count > menu.backStops) {
      cursor.index = menu.backStops
      cursor.byKeys = true
    } else
      cursor.reset()
    menu.keyboardLevelChange = false
  })

  // Pinned above the list, so the way back stays reachable in a submenu
  // taller than the card. Only present below the root level.
  Column {
    id: header
    readonly property real shownHeight: visible ? implicitHeight : 0
    visible: !menu.atRoot
    width: menu.width
    spacing: 0

    FoamyCursorSurface {
      id: backRow
      width: header.width
      height: FoamyStyle.controlHeight
      foreground: FoamyPalette.text
      hasCursor: menu.cursor.at(0) && !menu.atRoot
      byKeys: menu.cursor.byKeys
      onClicked: if (!menu.pointerSettling)
        menu.goBack()
      Accessible.role: Accessible.Button
      Accessible.name: FoamyI18n.t("Back")
      Accessible.description: menu.headerTitle

      FoamyIcon {
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        anchors.leftMargin: (Style.space(24) - width) / 2
        width: FoamyStyle.font.subtitle
        height: width
        name: "chevron-left"
        color: FoamyPalette.text
      }

      Text {
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        anchors.leftMargin: Style.space(28)
        anchors.right: parent.right
        anchors.rightMargin: FoamyStyle.rowPadding
        textFormat: Text.PlainText
        // Explicit, so a mirrored (RTL) card right-aligns it.
        horizontalAlignment: Text.AlignLeft
        text: menu.headerTitle
        color: FoamyPalette.text
        font.family: FoamyStyle.fontFamily
        font.pixelSize: FoamyStyle.font.body
        font.weight: Font.DemiBold
        elide: Text.ElideRight
      }
    }

    Item {
      width: header.width
      height: FoamyStyle.gapLarge
      Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: FoamyStyle.rowPadding
        anchors.rightMargin: FoamyStyle.rowPadding
        anchors.verticalCenter: parent.verticalCenter
        height: 1
        color: FoamyPalette.divider
      }
    }
  }

  component MenuRow: Item {
    required property int index
    readonly property int stop: menu.stopFor(index)
  }

  component PageButton: FoamyCursorSurface {
    required property int step
    required property int stop
    width: FoamyStyle.controlHeight
    height: width
    enabled: stop >= 0
    opacity: enabled ? 1 : FoamyStyle.disabledOpacity
    foreground: FoamyPalette.text
    hasCursor: enabled && menu.cursor.at(stop)
    byKeys: menu.cursor.byKeys
    onClicked: if (enabled && !menu.pointerSettling)
      menu.changePage(step, false)
    Accessible.role: Accessible.Button
    Accessible.name: step < 0 ? FoamyI18n.t("Previous page") : FoamyI18n.t("Next page")
    FoamyIcon {
      anchors.centerIn: parent
      width: FoamyStyle.font.title
      height: width
      name: (parent.step < 0) !== parent.LayoutMirroring.enabled ? "chevron-left" : "chevron-right"
      color: FoamyPalette.text
    }
  }

  Column {
    id: footer
    anchors.bottom: parent.bottom
    width: menu.width
    Text {
      visible: menu.hasBlockedChildren
      width: parent.width
      text: FoamyI18n.t("Submenu depth limit reached")
      textFormat: Text.PlainText
      wrapMode: Text.WordWrap
      horizontalAlignment: Text.AlignHCenter
      color: FoamyPalette.secondaryText
      font.family: FoamyStyle.fontFamily
      font.pixelSize: FoamyStyle.font.body
      Accessible.role: Accessible.StaticText
      Accessible.name: text
    }
    Item {
      visible: menu.page.count > 1
      width: parent.width
      height: FoamyStyle.controlHeight
      PageButton {
        id: previousButton
        anchors.left: parent.left
        step: -1
        stop: menu.previousStop
      }
      Text {
        anchors.left: previousButton.right
        anchors.right: nextButton.left
        anchors.verticalCenter: parent.verticalCenter
        horizontalAlignment: Text.AlignHCenter
        text: FoamyI18n.t("Page %1 of %2", [menu.page.index + 1, menu.page.count])
        textFormat: Text.PlainText
        color: FoamyPalette.secondaryText
        font.family: FoamyStyle.fontFamily
        font.pixelSize: FoamyStyle.font.body
        elide: Text.ElideRight
      }
      PageButton {
        id: nextButton
        anchors.right: parent.right
        step: 1
        stop: menu.nextStop
      }
    }
  }

  // A wheel notch scrolls about three rows, however the mouse splits it.
  FoamyWheelScroll {
    id: wheel
    target: flick
  }

  Flickable {
    id: flick
    y: header.shownHeight
    width: menu.width
    height: Math.max(0, menu.height - header.shownHeight - footer.implicitHeight)
    contentWidth: width
    contentHeight: list.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    flickableDirection: Flickable.VerticalFlick
    interactive: contentHeight > height

    ScrollBar.vertical: ScrollBar {
      policy: ScrollBar.AsNeeded
    }

    Column {
      id: list
      width: flick.width
      spacing: 0

      Repeater {
        id: rows
        model: menu.entries

        delegate: MenuRow {
          id: row
          required property var modelData

          readonly property bool hiddenRow: !!menu.hidden[index]
          readonly property bool separator: !!modelData.isSeparator
          readonly property bool rowEnabled: modelData.enabled !== false && !(menu.atDepthLimit && modelData.hasChildren)
          readonly property string label: TrayModel.menuLabel(modelData.text)
          readonly property string iconSource: TrayModel.iconSource(modelData.icon, function (name) {
            return Quickshell.hasThemeIcon(name)
          })
          readonly property bool checkable: !separator && modelData.buttonType !== undefined && modelData.buttonType !== QsMenuButtonType.None
          readonly property bool checked: modelData.checkState === Qt.Checked

          enabled: rowEnabled
          visible: !hiddenRow
          width: list.width
          implicitHeight: hiddenRow ? 0 : (separator ? FoamyStyle.gapLarge : FoamyStyle.controlHeight)
          opacity: rowEnabled ? 1 : FoamyStyle.disabledOpacity

          Accessible.role: separator ? Accessible.Separator : Accessible.MenuItem
          Accessible.name: label
          Accessible.checkable: checkable
          Accessible.checked: checked

          Rectangle {
            visible: row.separator
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: FoamyStyle.rowPadding
            anchors.rightMargin: FoamyStyle.rowPadding
            anchors.verticalCenter: parent.verticalCenter
            height: 1
            color: FoamyPalette.divider
          }

          FoamyCursorSurface {
            visible: !row.separator
            anchors.fill: parent
            foreground: FoamyPalette.text
            hasCursor: row.stop >= 0 && menu.cursor.at(row.stop)
            byKeys: menu.cursor.byKeys
            // Separators and disabled entries don't react to the pointer.
            cursorShape: row.stop >= 0 ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: if (row.stop >= 0 && !menu.pointerSettling)
              menu.activate(row.stop, false)

            FoamyIcon {
              visible: row.checkable && row.checked
              anchors.verticalCenter: parent.verticalCenter
              anchors.left: parent.left
              anchors.leftMargin: (Style.space(24) - width) / 2
              width: FoamyStyle.font.subtitle
              height: width
              name: "check"
              color: FoamyPalette.text
            }

            Image {
              id: entryIcon
              visible: row.iconSource !== ""
              anchors.verticalCenter: parent.verticalCenter
              anchors.left: parent.left
              anchors.leftMargin: Style.space(24)
              width: Style.space(16)
              height: width
              fillMode: Image.PreserveAspectFit
              // Decode at physical pixels: IconImage uses the logical size,
              // which leaves PNG icons upscaled and blurry on HiDPI displays.
              sourceSize.width: width * Screen.devicePixelRatio
              sourceSize.height: height * Screen.devicePixelRatio
              source: row.iconSource
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              anchors.left: parent.left
              anchors.leftMargin: entryIcon.visible ? Style.space(46) : Style.space(28)
              anchors.right: submenuIcon.visible ? submenuIcon.left : parent.right
              anchors.rightMargin: submenuIcon.visible ? FoamyStyle.gap : FoamyStyle.rowPadding
              textFormat: Text.PlainText
              horizontalAlignment: Text.AlignLeft
              text: row.label
              color: FoamyPalette.text
              font.family: FoamyStyle.fontFamily
              font.pixelSize: FoamyStyle.font.body
              elide: Text.ElideRight
            }

            FoamyIcon {
              id: submenuIcon
              visible: !!row.modelData.hasChildren
              anchors.verticalCenter: parent.verticalCenter
              anchors.right: parent.right
              anchors.rightMargin: FoamyStyle.rowPadding
              width: FoamyStyle.font.subtitle
              height: width
              name: "chevron-right"
              color: FoamyPalette.secondaryText
            }
          }
        }
      }
    }
  }
}

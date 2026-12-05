import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.SystemTray
import "TrayModel.js" as TrayModel

QtObject {
  id: root

  required property var widgets

  // Quickshell 0.3.2 exposes the SNI Id, but not its bus address. Count
  // passive items too: two registrations with one Id cannot be distinguished.
  readonly property var requests: {
    const items = SystemTray.items.values
    if (items.length > 64)
      return []
    const byId = new Map()
    for (const item of items) {
      const id = TrayModel.itemId(item)
      if (id)
        byId.set(id, byId.has(id) ? null : item)
    }
    const result = []
    for (const [id, item] of byId) {
      if (!item || item.status === Status.Passive)
        continue
      const revision = item.icon
      if (!revision || revision.length > TrayModel.ICON_URL_MAX || TrayModel.warpState(item))
        continue
      if (TrayModel.iconSource(revision, name => Quickshell.hasThemeIcon(name)))
        continue
      if (widgets.some(widget => !TrayModel.customGlyph(item, widget.setting("glyphs", null))))
        result.push({
          item: item,
          id: id,
          revision: revision
        })
    }
    return result
  }

  property var entries: []
  property var reading: null

  function imageFor(item) {
    const entry = entries.find(e => e.item === item && e.id === item.id && e.revision === item.icon)
    return entry && entry.image ? entry.image : ""
  }

  // Keep pending work in arrival order. A changed revision joins the tail,
  // so a frequently changing icon cannot starve another. Dropping an entry
  // also invalidates its outstanding read, even if the same Id returns.
  onRequestsChanged: {
    const next = entries.filter(e => requests.some(r => e.item === r.item && e.id === r.id && e.revision === r.revision))
    for (const request of requests) {
      if (!next.some(e => e.item === request.item))
        next.push(request)
    }
    entries = next
    schedule()
  }

  function schedule() {
    if (!reading && !coalesce.running && entries.some(e => e.image === undefined))
      coalesce.start()
  }

  readonly property Timer coalesce: Timer {
    interval: 60
    onTriggered: {
      const next = root.entries.find(e => e.image === undefined)
      if (next) {
        root.reading = next
        root.reader.exec(["/usr/bin/python3", "-I", decodeURIComponent(Qt.resolvedUrl("tray-pixmap.py").toString().replace(/^file:\/\//, "")), next.id])
      }
    }
  }

  function finish(frame) {
    if (!reading)
      return
    entries = entries.map(e => e === reading ? {
        item: e.item,
        id: e.id,
        revision: e.revision,
        image: frame
      } : e)
    reading = null
    schedule()
  }

  // One bounded encoder across all bars. Each retained frame is at most a
  // 256x256 RGBA PNG and there are at most 64 registered items.
  readonly property Process reader: Process {
    stdout: StdioCollector {
      id: bytes
    }
    onExited: function (code) {
      root.finish(code === 0 && bytes.text ? "data:image/png;base64," + bytes.text.trim() : "")
    }
    // FailedToStart emits only runningChanged on Quickshell 0.3.2.
    onRunningChanged: if (!running && root.reading)
      Qt.callLater(root.finish, "")
  }
}

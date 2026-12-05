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
      const attention = item.status === Status.NeedsAttention
      if ((!revision && !attention) || revision.length > TrayModel.ICON_URL_MAX || TrayModel.warpState(item))
        continue
      const trusted = TrayModel.iconSource(revision, name => Quickshell.hasThemeIcon(name))
      if (trusted && !attention)
        continue
      if (widgets.some(widget => !TrayModel.customGlyph(item, widget.setting("glyphs", null))))
        result.push({
          item: item,
          id: id,
          revision: revision,
          mode: trusted ? "attention-only" : attention ? "attention" : "normal"
        })
    }
    return result
  }

  property var entries: []
  property var reading: null

  readonly property var helper: ["/usr/bin/python3", "-I", decodeURIComponent(Qt.resolvedUrl("tray-pixmap.py").toString().replace(/^file:\/\//, ""))]
  property int membershipRevision: 0
  property int readMembership: 0

  readonly property Connections registrations: Connections {
    target: SystemTray.items
    function onValuesChanged() {
      root.membershipChanged()
    }
  }

  function membershipChanged() {
    membershipRevision++
    schedule()
  }

  // A registration can leave before Quickshell publishes the item. Only the
  // shared reader needs a watcher, and only while discovery is inconclusive.
  readonly property Process watcher: Process {
    running: root.entries.some(e => e.retryAfter !== undefined)
    command: root.helper.concat(["--watch-membership"])
    stdinEnabled: true
    stdout: SplitParser {
      onRead: root.membershipChanged()
    }
    Component.onDestruction: running = false
  }

  function imageFor(item) {
    const entry = entries.find(e => e.item === item && e.id === item.id)
    return entry && entry.image ? entry.image : ""
  }

  // Keep pending work in arrival order. A changed revision joins the tail,
  // so a frequently changing icon cannot starve another. Dropping an entry
  // also invalidates its outstanding read, even if the same Id returns.
  onRequestsChanged: {
    const next = entries.filter(e => requests.some(r => e.item === r.item && e.id === r.id && e.revision === r.revision && e.mode === r.mode))
    for (const request of requests) {
      if (!next.some(e => e.item === request.item)) {
        // Keep the displayed frame until the read settles, only for the
        // same registered object and Id. A replacement starts empty.
        const previous = entries.find(e => e.item === request.item && e.id === request.id)
        next.push(Object.assign({}, request, {
          image: previous?.image ?? "",
          pending: true
        }))
      }
    }
    entries = next
    schedule()
  }

  // A live peer with an unknown Id makes discovery inconclusive. Retry once
  // per membership change, after fresh requests, without evicting valid frames.
  function nextEntry() {
    return entries.find(e => e.pending) || entries.find(e => e.retryAfter !== undefined && e.retryAfter !== membershipRevision)
  }

  function schedule() {
    if (!reading && !coalesce.running && nextEntry())
      coalesce.start()
  }

  readonly property Timer coalesce: Timer {
    interval: 60
    onTriggered: {
      const next = root.nextEntry()
      if (next) {
        root.readMembership = root.membershipRevision
        root.reading = next
        root.reader.exec(root.helper.concat([next.id, next.mode]))
      }
    }
  }

  function finish(frame, retryAfter) {
    if (!reading)
      return
    entries = entries.map(e => e === reading ? {
        item: e.item,
        id: e.id,
        revision: e.revision,
        mode: e.mode,
        retryAfter: retryAfter,
        image: retryAfter === undefined ? frame : e.image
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
    onExited: function (code, status) {
      // The two-second process deadline can also interrupt discovery.
      const retryable = code === 2 || status !== 0
      root.finish(code === 0 && bytes.text ? "data:image/png;base64," + bytes.text.trim() : "", retryable ? root.readMembership : undefined)
    }
    // FailedToStart emits only runningChanged on Quickshell 0.3.2.
    onRunningChanged: if (!running && root.reading)
      Qt.callLater(root.finish, "")
  }
}

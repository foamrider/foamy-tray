import QtQuick
import Quickshell.Io

QtObject {
  id: root

  required property string revision
  property string reading: ""
  property string image: ""

  // Coalesce change signals and discard an overtaken read. The qspixmap URL
  // is only a revision token. It never becomes an image source.
  onRevisionChanged: if (!reader.running)
    coalesce.start()
  Component.onCompleted: coalesce.start()
  readonly property Timer coalesce: Timer {
    interval: 60
    onTriggered: {
      root.reading = root.revision
      root.reader.running = true
    }
  }
  function finish(frame) {
    if (reading === revision)
      image = frame
    else
      coalesce.start()
    reading = ""
  }

  readonly property Process reader: Process {
    command: ["/usr/bin/python3", "-I", decodeURIComponent(Qt.resolvedUrl("onepassword-pixmap.py").toString().replace(/^file:\/\//, ""))]
    // The owned encoder writes at most one 256x256 RGBA PNG as base64.
    stdout: StdioCollector {
      id: bytes
    }
    onExited: function (code) {
      root.finish(code === 0 ? "data:image/png;base64," + bytes.text.trim() : "")
    }
    // FailedToStart emits only runningChanged on Quickshell 0.3.2.
    onRunningChanged: if (!running && root.reading)
      root.finish("")
  }
}

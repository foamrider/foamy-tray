import QtQuick
import QtTest
import Quickshell.Services.SystemTray
import Quickshell.Io
import "harness"
import "plugin" as Plugin

Window {
  id: scene
  visible: true
  width: 320
  height: 80

  MockBar {
    id: fixtureBar
    _moduleWidgets: () => [first, second]
  }
  Plugin.Tray {
    id: first
    bar: fixtureBar
  }
  Plugin.Tray {
    id: second
    bar: fixtureBar
    y: 40
  }

  TestResult {
    id: capture
  }

  // Sample the rendered center of each tray icon on the private offscreen window.
  IpcHandler {
    target: "artwork"
    function hideBars(): void {
      first.visible = false
      second.visible = false
    }
    function state(id: string): string {
      const frames = [first, second].map(widget => {
        const index = widget.trayItems.findIndex(item => item.id === id)
        const anchor = widget.trayAnchor(index)
        if (!anchor?.iconSource)
          return null
        const image = capture.grabImage(anchor)
        const x = Math.floor(image.width / 2)
        const y = Math.floor(image.height / 2)
        return [image.red(x, y), image.green(x, y), image.blue(x, y)]
      })
      return JSON.stringify({
        items: SystemTray.items.values.map(item => item.id),
        frames: frames,
        busy: !!first.pixmaps?.reading
      })
    }
  }
}

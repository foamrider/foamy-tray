import QtQuick
import QtTest
import Quickshell
import Quickshell.Services.SystemTray
import "plugin" as Plugin
import "plugin/kit"
import "plugin/TrayModel.js" as TrayModel

Window {
  id: scene
  visible: true
  width: Number(Quickshell.env("FOAMY_MENU_WIDTH"))
  height: 80
  color: FoamyPalette.menuFill
  property var actions: []
  readonly property var sample: [
    {
      text: "Open"
    },
    {
      text: "Options",
      hasChildren: true
    },
    {
      text: "Preferences"
    },
    {
      text: "Radio"
    },
    {
      text: "About"
    }
  ]

  Rectangle {
    anchors.fill: parent
    color: scene.color
  }

  Plugin.TrayMenu {
    id: menu
    x: 8
    y: 8
    width: scene.width - 16
    height: Math.min(implicitHeight, scene.height - 16)
    pageSize: 2
    previewEntries: scene.sample
    onTrigger: entry => {
      if (entryModel)
        entry.triggered()
      else
        scene.actions.push(entry.text)
    }
    onEnter: (entry, title) => scene.actions.push(title)
    onDismiss: scene.actions.push("dismiss")
    onSwitchMenu: direction => scene.actions.push(direction)
    TestEvent {
      id: input
    }
  }

  // Inspect instantiated app rows, including any outside the clipped viewport.
  function labels(item) {
    let result = []
    if (item.Accessible.role === Accessible.MenuItem)
      result.push(item.Accessible.name)
    for (const child of item.children)
      result = result.concat(labels(child))
    return result
  }

  function find(item, name) {
    if (item.visible && item.Accessible.name === name)
      return item
    for (const child of item.children) {
      const target = find(child, name)
      if (target)
        return target
    }
    return null
  }

  function check(value, message) {
    if (!value)
      throw new Error(message)
  }

  function key(code, modifiers) {
    check(input.keyClick(code, modifiers || Qt.NoModifier, 0), "key event delivered")
  }

  function click(name) {
    const target = find(menu, name)
    check(target && target.enabled, name + " available")
    check(input.mouseClick(target, target.width / 2, target.height / 2, Qt.LeftButton, Qt.NoModifier, 0), name + " click delivered")
  }

  function capture(name, next) {
    scene.contentItem.grabToImage(image => {
      try {
        check(image.saveToFile(Quickshell.env("FOAMY_OUT") + "/" + name + ".png"), "saved " + name)
        next()
      } catch (err) {
        console.log("FOAMY FAIL", String(err))
        Qt.quit()
      }
    })
  }

  property QtObject openAction: QtObject {
    property string text: "Open"
    property bool enabled: true
  }

  function disableSelection() {
    input.mouseMove(scene.contentItem, 1, 1, 0, Qt.NoButton, Qt.NoModifier)
    menu.previewEntries = [openAction, sample[1]]
    menu.reset()
    key(Qt.Key_Down)
    check(menu.entryAt(menu.cursor.index) === openAction, "Open is selected before it is disabled")
    openAction.enabled = false
    key(Qt.Key_Return)
    check(menu.cursor.index === -1 && actions.join() === "Preferences,About,-1,dismiss", "disabling Open leaves its sibling unselected")
  }

  function pages() {
    check(labels(menu).join() === "Open,Options", "expected two instantiated app rows, found " + labels(menu))
    menu.reset()
    input.keyClickChar("j", Qt.NoModifier, 0)
    key(Qt.Key_Down)
    check(menu.flick.contentY > 0, "Down reveals the next row in a short viewport")
    input.keyClickChar("k", Qt.NoModifier, 0)
    check(menu.flick.contentY === 0, "k reveals the first row again: " + [menu.cursor.index, menu.flick.contentY, menu.flick.height, menu.flick.contentHeight])
    key(Qt.Key_Down)
    key(Qt.Key_Down)
    key(Qt.Key_Return)
    check(labels(menu).join() === "Preferences,Radio", "Enter opens the next page")
    scene.height = 184
    key(Qt.Key_Space)
    check(actions.join() === "Preferences", "Space activates the first app entry on the new page")
    capture("middle", lastPage)
  }

  function lastPage() {
    click("Next page")
    check(labels(menu).join() === "About", "last page exposes the remaining action")
    click("About")
    check(actions.join() === "Preferences,About", "pointer activates the last action")
    click("Previous page")
    check(labels(menu).join() === "Preferences,Radio", "pointer can return to the previous page")
    key(Qt.Key_Backtab)
    key(Qt.Key_Escape)
    check(actions.join() === "Preferences,About,-1,dismiss", "app switching and close remain available")
    disableSelection()
    menu.previewEntries = [
      {
        text: "One"
      }
    ]
    check(labels(menu).join() === "One" && !find(menu, "Next page"), "shrinking to one page removes the pager")
    menu.reset()
    menu.depth = TrayModel.MENU_DEPTH_MAX
    menu.title = "Options"
    menu.previewEntries = [
      {
        text: "Deep",
        hasChildren: true
      },
      {
        text: "Run"
      }
    ]
    Qt.callLater(depthLimit)
  }

  function depthLimit() {
    check(find(menu, "Submenu depth limit reached"), "the unsupported level is explained")
    key(Qt.Key_Down)
    key(Qt.Key_Down)
    key(Qt.Key_Right)
    key(Qt.Key_Space)
    check(actions.join() === "Preferences,About,-1,dismiss,Run", "navigation skips the blocked submenu and can activate its sibling")
    capture("depth", function () {
      menu.depth = 0
      menu.height = scene.height - 16
      menu.reset()
      menu.pageSize = TrayModel.MENU_PAGE_MAX
      menu.entryModel = opener.children
      Qt.callLater(scene.afterNativeLayout)
    })
  }

  QsMenuOpener {
    id: opener
    menu: SystemTray.items.values[0]?.menu ?? null
  }

  Connections {
    target: opener.children
    function onValuesChanged() {
      if (menu.entryModel)
        Qt.callLater(scene.afterNativeLayout)
    }
  }

  property string nativeStage: "full"
  function afterNativeLayout() {
    // Deliver pointer events after Qt has positioned the new rows and pager.
    scene.contentItem.grabToImage(scene.nativePages)
  }
  function nativePages() {
    try {
      const count = opener.children.rowCount()
      if (nativeStage === "full" && count === 129) {
        nativeStage = "shrink"
        const checkPage = (first, last) => {
          const rows = labels(menu)
          check(rows.length === last - first + 1 && rows.every((label, i) => label === "Action " + (first + i)), "expected D-Bus actions " + first + " through " + last + ", found " + rows)
        }
        checkPage(1, 64)
        click("Next page")
        checkPage(65, 128)
        click("Next page")
        checkPage(129, 129)
        click("Action 129")
      } else if (nativeStage === "shrink" && count === 65) {
        nativeStage = "reorder"
        check(labels(menu).join() === "Action 65" && find(menu, "Previous page")?.enabled && find(menu, "Next page")?.enabled === false, "shrinking on page three selects the new last page: " + labels(menu))
        click("Previous page")
        const first = find(menu, "Action 1")
        input.mouseMove(first, first.width / 2, first.height / 2, 0, Qt.NoButton, Qt.NoModifier)
        menu.reset()
        key(Qt.Key_Down)
        key(Qt.Key_Return)
      } else if (nativeStage === "reorder" && count === 66) {
        nativeStage = "crossPage"
        check(labels(menu)[0] === "Action 2", "Action 2 moved to the first row")
        check(menu.entryAt(menu.cursor.index)?.text === "Action 1", "the native menu keeps the selected entry after a layout update: " + menu.cursor.index)
        const selected = find(menu, "Action 1")
        const top = selected.mapToItem(menu.flick, 0, 0).y
        check(top >= -1 && top + selected.height <= menu.flick.height + 1, "the keyboard-selected action remains visible after reorder")
        key(Qt.Key_Return)
      } else if (nativeStage === "crossPage" && count === 67) {
        nativeStage = "remove"
        check(menu.page.index === 1 && menu.entryAt(menu.cursor.index)?.text === "Action 1", "the selected action follows a native reorder onto the next page")
        key(Qt.Key_Return)
      } else if (nativeStage === "remove" && count === 66) {
        check(menu.cursor.index === -1, "removing the selected native action clears the cursor")
        key(Qt.Key_Return)
        console.log("FOAMY DONE")
        Qt.quit()
      }
    } catch (err) {
      console.log("FOAMY FAIL", String(err))
      Qt.quit()
    }
  }

  property bool started: false
  onAfterAnimating: if (active && !started) {
    started = true
    menu.forceActiveFocus()
    scene.contentItem.grabToImage(function () {
      try {
        pages()
      } catch (err) {
        console.log("FOAMY FAIL", String(err))
        Qt.quit()
      }
    })
  }
}

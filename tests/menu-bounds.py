#!/usr/bin/env python3
"""Exercise bounded tray menu pages with preview entries and a private D-Bus menu on an offscreen window."""

import os
from pathlib import Path
import shutil
import subprocess
import sys

PLUGIN = Path(__file__).resolve().parents[1]
KIT = Path(os.environ.get("FOAMY_KIT", Path.home() / "GitHub/Personal/foamy-kit"))


def layout_after_click(actions, item_id):
    if item_id == 129:
        return actions[:65]
    if item_id != 1:
        return None
    # Change membership on each reorder so Quickshell publishes the new layout.
    if actions[0] == 1:
        return [*actions[1:30], 1, *actions[30:], 66]
    remaining = [action for action in actions if action != 1]
    if len(actions) == 66:
        return [*remaining, 1, 67]
    return remaining


def serve(socket, receipt):
    import dbus
    import dbus.service
    from dbus.mainloop.glib import DBusGMainLoop
    from gi.repository import GLib

    if os.environ.get("DBUS_SESSION_BUS_ADDRESS") != f"unix:path={socket}":
        raise RuntimeError("menu fixture requires the harness's private bus")
    DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()
    menu_interface = "com.canonical.dbusmenu"
    watcher = "org.kde.StatusNotifierWatcher"

    class Fixture(dbus.service.Object):
        actions = list(range(1, 130))
        revision = 1

        @dbus.service.method(dbus.PROPERTIES_IFACE, in_signature="s", out_signature="a{sv}")
        def GetAll(self, interface):
            if interface == menu_interface:
                return {"Version": dbus.UInt32(3), "Status": "normal", "TextDirection": "ltr"}
            return {"Id": "menu-pages", "Title": "Menu pages", "Status": "Active", "Menu": dbus.ObjectPath("/Menu")}

        @dbus.service.method(menu_interface, in_signature="iias", out_signature="u(ia{sv}av)")
        def GetLayout(self, _parent, _depth, _names):
            children = dbus.Array(signature="v")
            for number in self.actions:
                props = dbus.Dictionary({"label": f"Action {number}"}, signature="sv")
                entry = (dbus.Int32(number), props, dbus.Array(signature="v"))
                children.append(dbus.Struct(entry, signature="ia{sv}av", variant_level=1))
            return self.revision, (0, {"children-display": "submenu"}, children)

        @dbus.service.method(menu_interface, in_signature="i", out_signature="b")
        def AboutToShow(self, _item_id):
            return False

        @dbus.service.method(menu_interface, in_signature="isvu")
        def Event(self, item_id, event, _data, _timestamp):
            if event == "clicked":
                with receipt.open("a") as stream:
                    print(int(item_id), file=stream)
                updated = layout_after_click(self.actions, item_id)
                if updated is None:
                    return
                self.actions = updated
                self.revision += 1
                self.LayoutUpdated(self.revision, 0)

        @dbus.service.signal(menu_interface, signature="ui")
        def LayoutUpdated(self, _revision, _parent):
            pass

    def register(owner):
        if owner:
            proxy = bus.get_object(owner, "/StatusNotifierWatcher")
            proxy.RegisterStatusNotifierItem("/Menu", dbus_interface=watcher)

    fixture = Fixture(bus, "/Menu")
    bus.watch_name_owner(watcher, register)
    GLib.MainLoop().run()
    fixture.remove_from_connection()


def main():
    sys.path.insert(0, str(KIT / "preview"))
    import harness

    scene = (PLUGIN / "tests/qml/MenuBounds.qml").read_text()
    for host in harness.available_hosts(what="tray menu pages"):
        for width, theme in [(168, "dark"), (320, "light")]:
            with harness.Run(host, scene, plugin=PLUGIN, theme=theme, bus="private") as run:
                run.env["FOAMY_MENU_WIDTH"] = str(width)
                run.start_buses()
                receipt = run.base / "clicked"
                fixture = subprocess.Popen(
                    ["/usr/bin/python3", "-I", __file__, "serve", str(run.sockets / "bus"), str(receipt)], env=run.env
                )
                try:
                    # Allow both full-page replacements and the cross-page move to render.
                    run.run(timeout=25)
                finally:
                    fixture.kill()
                    fixture.wait(timeout=3)
                clicks = receipt.read_text().splitlines() if receipt.exists() else []
                if not run.ok or run.host_commands() or clicks != ["129", "1", "1", "1"]:
                    print(f"Expected clicks on 129, then 1 before and after a reorder, received {clicks}")
                    print(run.log)
                    return 1
                if dest := os.environ.get("FOAMY_MENU_SHOTS"):
                    for png in run.out.glob("*.png"):
                        shutil.copyfile(png, Path(dest) / f"{host}-{width}-{png.name}")
                print(f"PASS D-Bus page shrink and selected action reorder, Omarchy {host}, {width}px, {theme}")
    return 0


if __name__ == "__main__":
    if sys.argv[1:2] == ["serve"]:
        serve(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        raise SystemExit(main())

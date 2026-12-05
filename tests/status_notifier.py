"""Synthetic tray apps for tests/runtime.py: synthetic StatusNotifierItems and DBusMenus.

Runs only on the private bus that tests/runtime.py gets from the foamy-kit
harness; it refuses to start on any other bus.

  status_notifier.py <status-file> <events-file>

Line 1 of the status file is the first app's status (Passive/Active/
NeedsAttention), line 2 the second app's, line 3 a Spotify-like app's that
hides to the tray, line 4 an app without a DBusMenu, line 5 a Steam-like app
that the tray draws as a glyph, line 6 an app whose tray icon names a file by
its path, line 7 an app whose tray icon is a file in its own icon directory,
line 8 WARP with a theme icon, line 9 WARP, line 10 1Password, and line 11 Discord. WARP's line accepts the
current icon basename after the status. Menu and item actions go to the events file.
"""

import os
import sys
from pathlib import Path

import dbus
import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

if os.environ.get("FOAMY_TRAY_PRIVATE_BUS") != os.environ.get("DBUS_SESSION_BUS_ADDRESS"):
    sys.exit("status_notifier.py: refusing to run outside the test's private bus")

DBusGMainLoop(set_as_default=True)
bus = dbus.SessionBus()
status_file = Path(sys.argv[1])
events_file = Path(sys.argv[2])
SNI = "org.kde.StatusNotifierItem"
MENU = "com.canonical.dbusmenu"
PROPS = "org.freedesktop.DBus.Properties"
PIXMAP = dbus.Array([(16, 16, dbus.ByteArray(bytes([255, 125, 90, 210]) * 256))], signature="(iiay)")
# All client paths point to ordinary images in a private fixture directory.
CLIENT_ICONS = events_file.parent / "client-icons"
MENU_PNG = events_file.parent / "menu-image.png"


class Menu(dbus.service.Object):
    """A minimal com.canonical.dbusmenu server over a static tree."""

    def __init__(self, path, owner, tree, icon_theme_path=()):
        super().__init__(bus, path)
        self.path = path
        self.owner = owner
        self.icon_theme_path = list(icon_theme_path)
        self.items = {}
        self.children = {}
        self._index(0, {"children-display": "submenu"}, tree)

    def _index(self, item_id, props, children):
        self.items[item_id] = props
        self.children[item_id] = [child[0] for child in children]
        for child_id, child_props, grandchildren in children:
            if grandchildren:
                child_props = dict(child_props, **{"children-display": "submenu"})
            self._index(child_id, child_props, grandchildren)

    def _props(self, item_id, names):
        props = self.items.get(item_id, {})
        if names:
            props = {key: value for key, value in props.items() if key in names}
        return dbus.Dictionary(props, signature="sv")

    def _layout(self, item_id, depth, names):
        children = []
        if depth != 0:
            for child in self.children.get(item_id, []):
                children.append(
                    dbus.Struct(self._layout(child, depth - 1, names), signature="ia{sv}av", variant_level=1)
                )
        return (dbus.Int32(item_id), self._props(item_id, names), dbus.Array(children, signature="v"))

    @dbus.service.method(MENU, in_signature="iias", out_signature="u(ia{sv}av)")
    def GetLayout(self, parent, depth, names):
        return dbus.UInt32(1), dbus.Struct(self._layout(parent, depth, names), signature="ia{sv}av")

    @dbus.service.method(MENU, in_signature="aias", out_signature="a(ia{sv})")
    def GetGroupProperties(self, ids, names):
        ids = ids or list(self.items)
        return dbus.Array(
            [dbus.Struct((dbus.Int32(i), self._props(i, names)), signature="ia{sv}") for i in ids if i in self.items],
            signature="(ia{sv})",
        )

    @dbus.service.method(MENU, in_signature="is", out_signature="v")
    def GetProperty(self, item_id, name):
        return self.items[item_id][name]

    @dbus.service.method(MENU, in_signature="isvu", out_signature="")
    def Event(self, item_id, event, data, timestamp):
        with events_file.open("a") as out:
            out.write(f"{self.owner} {item_id} {event}\n")

    @dbus.service.method(MENU, in_signature="a(isvu)", out_signature="ai")
    def EventGroup(self, events):
        for item_id, event, data, timestamp in events:
            self.Event(item_id, event, data, timestamp)
        return dbus.Array([], signature="i")

    @dbus.service.method(MENU, in_signature="i", out_signature="b")
    def AboutToShow(self, item_id):
        return False

    @dbus.service.method(MENU, in_signature="ai", out_signature="aiai")
    def AboutToShowGroup(self, ids):
        return dbus.Array([], signature="i"), dbus.Array([], signature="i")

    @dbus.service.method(PROPS, in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface):
        return {
            "Version": dbus.UInt32(3),
            "TextDirection": "ltr",
            "Status": "normal",
            "IconThemePath": dbus.Array(self.icon_theme_path, signature="s"),
        }

    @dbus.service.method(PROPS, in_signature="ss", out_signature="v")
    def Get(self, interface, key):
        return self.GetAll(interface)[key]

    @dbus.service.signal(MENU, signature="ui")
    def LayoutUpdated(self, revision, parent):
        pass


DISCORD_ID = "discord_status_icon_1"
PASSWORD_ID = "1Password_status_icon_2"
bus.request_name("org.foamy.TrayFixture")
PASSWORD_BUS = dbus.service.BusName(f"org.freedesktop.StatusNotifierItem-{os.getpid()}-2", bus=bus)


class Item(dbus.service.Object):
    def __init__(
        self,
        path,
        item_id,
        title,
        line,
        menu,
        tooltip="",
        icon_name="",
        icon_theme_path="",
        pixmap=True,
        icon_dir=None,
        connection=bus,
    ):
        super().__init__(connection, path)
        self.bus = connection
        self.path = path
        self.item_id = item_id
        self.title = title
        self.tooltip = tooltip
        self.icon_name = icon_name
        self.icon_theme_path = icon_theme_path
        # False for an app that sends no in-memory icon (an empty IconPixmap).
        self.pixmap = PIXMAP if pixmap else dbus.Array([], signature="(iiay)")
        self.frame = ""
        # Where the file lives that the status line names after the status.
        self.icon_dir = icon_dir
        self.line = line
        # The item's exported Menu, or None for an app without a DBusMenu.
        self.menu_path = menu.path if menu else None
        self.status = "Passive"
        self.registered = False
        self.id_readers = set()

    @dbus.service.method(PROPS, in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface):
        props = {
            "Category": "ApplicationStatus",
            "Id": self.item_id,
            "Title": self.title,
            "Status": self.status,
            "IconName": self.icon_name,
            "IconPixmap": self.pixmap,
            "ItemIsMenu": self.item_id in ("asterisk", "foamy-path-icon"),
            "ToolTip": dbus.Struct(("", dbus.Array([], signature="(iiay)"), self.tooltip, ""), signature="sa(iiay)ss"),
        }
        if self.item_id == PASSWORD_ID:
            props["OverlayIconName"] = str(CLIENT_ICONS / "password-overlay.png")
        # An app without a DBusMenu has no Menu property.
        if self.menu_path:
            props["Menu"] = dbus.ObjectPath(self.menu_path)
        # Where Quickshell looks for an IconName that the icon theme lacks.
        if self.icon_theme_path:
            props["IconThemePath"] = self.icon_theme_path
        return props

    @dbus.service.method(PROPS, in_signature="ss", out_signature="v", sender_keyword="sender")
    def Get(self, interface, key, sender):
        # A native reader pins Id and IconPixmap on the same connection.
        # Count its reads separately from Quickshell's own property refresh.
        if self.item_id == DISCORD_ID:
            if key == "Id":
                self.id_readers.add(sender)
            elif key == "IconPixmap" and sender in self.id_readers:
                self.record("pixmap-" + self.frame)
                self.id_readers.discard(sender)
        return self.GetAll(interface)[key]

    def record(self, method):
        with events_file.open("a") as out:
            out.write(f"{self.path} - {method}\n")

    @dbus.service.method(SNI, in_signature="ii", out_signature="")
    def Activate(self, x, y):
        self.record("activate")

    @dbus.service.method(SNI, in_signature="ii", out_signature="")
    def SecondaryActivate(self, x, y):
        self.record("secondary-activate")

    @dbus.service.method(SNI, in_signature="ii", out_signature="")
    def ContextMenu(self, x, y):
        self.record("context-menu")

    @dbus.service.signal(PROPS, signature="sa{sv}as")
    def PropertiesChanged(self, interface, _changed, _invalidated):
        pass

    @dbus.service.signal(SNI, signature="s")
    def NewStatus(self, status):
        pass

    @dbus.service.signal(SNI, signature="")
    def NewIcon(self):
        pass

    def poll(self):
        if not self.registered:
            try:
                watcher = self.bus.get_object("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher")
                address = PASSWORD_BUS.get_name() if self.item_id == PASSWORD_ID else self.path
                watcher.RegisterStatusNotifierItem(address, dbus_interface="org.kde.StatusNotifierWatcher")
                self.registered = True
            except dbus.DBusException:
                return True
        lines = status_file.read_text().split("\n") if status_file.exists() else []
        fields = lines[self.line].split() if len(lines) > self.line else []
        status = fields[0] if fields else "Passive"
        if self.item_id in (PASSWORD_ID, DISCORD_ID):
            frame = fields[1] if len(fields) > 1 else "first"
            if self.frame != frame:
                self.frame = frame
                pixel = bytes([255, 125, 90, 210] if frame == "first" else [128, 40, 160, 200])
                if self.item_id == DISCORD_ID:
                    pixel = bytes([255, 80, 100, 230] if frame == "first" else [255, 200, 70, 65])
                data = pixel * 256 if frame != "invalid" else b"short"
                self.pixmap = dbus.Array([(16, 16, dbus.ByteArray(data))], signature="(iiay)")
                self.NewIcon()
        if self.icon_dir and len(fields) > 1 and str(self.icon_dir / fields[1]) != self.icon_name:
            self.icon_name = str(self.icon_dir / fields[1])
            self.NewIcon()
        if status != self.status:
            self.status = status
            self.NewStatus(status)
        return True


# Menu icons: "Open window" names a client PNG by absolute path, "Quit" names one
# through the menu's IconThemePath fallback, "Stations" is a plain theme name.
first_menu = Menu(
    "/org/foamy/One/Menu",
    "/org/foamy/One",
    [
        (1, {"label": "Open window", "icon-name": str(CLIENT_ICONS / "menu-path.png")}, []),
        (2, {"type": "separator"}, []),
        (
            3,
            {"label": "Stations", "icon-name": "plus"},
            [
                (31, {"label": "Radio A", "toggle-type": "radio", "toggle-state": 0}, []),
                (32, {"label": "Radio B", "toggle-type": "radio", "toggle-state": 1}, []),
            ],
        ),
        # A label with line breaks: the row must still draw one line.
        (4, {"label": "Offline mode\nsecond line\nthird line", "enabled": False}, []),
        (5, {"label": "Quit", "icon-name": "foamy-menu-local"}, []),
    ],
    icon_theme_path=[str(CLIENT_ICONS)],
)
second_menu = Menu(
    "/org/foamy/Two/Menu",
    "/org/foamy/Two",
    [
        # An in-memory icon (icon-data), as most toolkits send, and a label
        # with markup, which the menu must draw as plain text.
        (1, {"label": "<b>Second</b> action", "icon-data": dbus.ByteArray(MENU_PNG.read_bytes())}, []),
        # A menu taller than any screen, so it scrolls, ending with an
        # oversized label holding C0 control characters.
        *[(100 + n, {"label": f"Item {n}"}, []) for n in range(1, 40)],
        (140, {"label": "Item 40\x07\x1b\x7f\u009f " + "Z" * 5000}, []),
    ],
)
# Spotify's real menu layout (busctl, read-only).
spotify_menu = Menu(
    "/org/foamy/Spotify/Menu",
    "/org/foamy/Spotify",
    [
        (2, {"label": "Minimize to Tray", "visible": False}, []),
        (3, {"label": "Show Spotify"}, []),
        (4, {"type": "separator"}, []),
        (5, {"label": "Exit"}, []),
    ],
)
# The shape of Spotify's menu (two entries around a separator), so a card
# that switches from one menu to the other keeps its size.
steam_menu = Menu(
    "/org/foamy/Steam/Menu",
    "/org/foamy/Steam",
    [
        (1, {"label": "Library"}, []),
        (2, {"type": "separator"}, []),
        (3, {"label": "Exit Steam"}, []),
    ],
)
items = [
    Item("/org/foamy/One", "foamy-test", "Test app", 0, first_menu, icon_name="plus"),
    # An oversized, multi-line tooltip title with markup, as any app may send.
    Item("/org/foamy/Two", "asterisk", "Second app", 1, second_menu, "<b>Second</b> " + "A" * 20000 + "\nline" * 60),
    Item("/org/foamy/Spotify", "spotify-client", "spotify", 2, spotify_menu),
    Item("/org/foamy/Plain", "foamy-plain", "Plain app", 3, None),
    Item(
        "/org/foamy/Steam",
        "steam",
        "Steam",
        4,
        steam_menu,
        icon_name=str(CLIENT_ICONS / "glyph-icon.png"),
        pixmap=False,
    ),
    # Tray icons that name a file: by its path, and by a name that only the
    # app's own icon directory (IconThemePath) has.
    Item(
        "/org/foamy/PathIcon",
        "foamy-path-icon",
        "Path icon app",
        5,
        None,
        icon_name=str(CLIENT_ICONS / "path-icon.png"),
        pixmap=False,
    ),
    Item(
        "/org/foamy/DirIcon",
        "foamy-dir-icon",
        "Icon directory app",
        6,
        None,
        icon_name="foamy-dir-icon",
        icon_theme_path=str(CLIENT_ICONS),
        pixmap=False,
    ),
    Item("/StatusNotifierItem", PASSWORD_ID, "Spotify", 9, spotify_menu),
    Item("/org/foamy/Themed", "warp-themed", "warp-taskbar", 7, None, icon_name="plus"),
    Item(
        "/org/foamy/Warp",
        "foamy-warp",
        "warp-taskbar",
        8,
        None,
        icon_name=str(CLIENT_ICONS / "connected.png"),
        pixmap=False,
        icon_dir=CLIENT_ICONS,
    ),
]
# These deferred icons can be displayed by Qt but exceed the reader's size limit.
for item in items:
    if item.item_id in ("asterisk", "foamy-plain"):
        item.pixmap = dbus.Array([(257, 1, dbus.ByteArray(bytes(257 * 4)))], signature="(iiay)")
for item in items:
    GLib.timeout_add(50, item.poll)


def poll_discord():
    # Closing the private connection unregisters this SNI. A later launch
    # uses the same Id and path on a new bus owner, as a real restart does.
    global discord
    lines = status_file.read_text().splitlines()
    state = lines[10].split() if len(lines) > 10 else []
    if not state or state[0] == "Gone":
        if discord:
            discord.remove_from_connection()
            discord.bus.close()
            discord = None
    else:
        if discord is None:
            connection = dbus.bus.BusConnection(os.environ["FOAMY_TRAY_PRIVATE_BUS"])
            discord = Item("/org/foamy/Discord", DISCORD_ID, "Discord", 10, None, connection=connection)
        discord.poll()
    return True


def poll_menu_peers():
    lines = status_file.read_text().splitlines()
    if lines[13:14] == ["fill-registry"] and not passive_fillers:
        # Add passive registrations without adding bar buttons.
        for index in range(54):
            item = Item(f"/org/foamy/Filler{index}", f"filler-{index}", "Passive", 14, None, pixmap=False)
            passive_fillers.append(item)
            item.poll()
    for index, path in ((11, "/org/foamy/MenuApp"), (12, "/org/foamy/MenuPeer")):
        fields = lines[index].split() if len(lines) > index else []
        item = menu_peers.get(index)
        if not fields:
            if item:
                item.remove_from_connection()
                item.bus.close()
                del menu_peers[index]
            continue
        _, item_id = fields
        if item is None:
            connection = dbus.bus.BusConnection(os.environ["FOAMY_TRAY_PRIVATE_BUS"])
            item = Item(path, item_id, "Menu fixture", index, None, connection=connection)
            menu_peers[index] = item
        elif item.item_id != item_id:
            item.item_id = item_id
            item.PropertiesChanged(SNI, {"Id": item_id}, [])
        item.poll()
    return True


menu_peers = {}
passive_fillers = []
GLib.timeout_add(50, poll_menu_peers)
discord = None
GLib.timeout_add(50, poll_discord)
GLib.MainLoop().run()

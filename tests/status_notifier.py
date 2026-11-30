"""Synthetic tray apps for tests/runtime.py: four with DBusMenus, five without.

Runs only on the private bus that tests/runtime.py gets from the foamy-kit
harness; it refuses to start on any other bus.

  status_notifier.py <status-file> <events-file>

Line 1 of the status file is the first app's status (Passive/Active/
NeedsAttention), line 2 the second app's, line 3 a Spotify-like app's that
hides to the tray, line 4 an app without a DBusMenu, line 5 a Steam-like app
that the tray draws as a glyph, line 6 an app whose tray icon names a file by
its path, line 7 an app whose tray icon is a file in its own icon directory,
line 8 a WARP-like app whose tray icon is a file that the line names after
the status, relative to the home ("Active root-icons/connected.png"; a third
word "swap" first replaces root-icons/swap.png by a FIFO, and "no-timeout"
puts a timeout that cannot start on the shell's PATH until a line without
it), line 9 a WARP app whose line may name its file the same way (Passive
when missing).
Menu clicks are appended to the events file as "<item path> <menu id> <event>",
item method calls as "<item path> - <method>", an open of a watched icon file
as "<owner> - icon opened" and the swap as "swapped swap.png".
"""

import os
import struct
import sys
import threading
import zlib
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
# FIFOs with no writer, as a hostile app may point its menu icons at: opening
# one blocks until a writer appears, so the shell must never open them.
FIFOS = events_file.parent / "fifo-icons"
FIFOS.mkdir(exist_ok=True)
for fifo in ("fifo.png", "foamy-fifo"):
    if not (FIFOS / fifo).exists():
        os.mkfifo(FIFOS / fifo)
# Icon files the shell must not open at all, each a FIFO: the Steam-like
# app's (the tray draws that app as a glyph) and the tray icons of two apps,
# one named by its path and one only in the app's own icon directory. An
# open is logged, and the FIFO is replaced by an empty file before the
# opener can go on, so no open of it blocks the shell, now or later.
GLYPH_ICON = FIFOS / "glyph-icon.png"
PATH_ICON = FIFOS / "path-icon.png"
DIR_ICON = FIFOS / "foamy-dir-icon"
# The WARP-like app's icons, named by their path as WARP names its own: in
# a folder of the home that the user owns, and in ROOT_ICONS, which
# tests/runtime.py's stand-in for stat shows as owned by root, as a
# package's folder under /usr is. scaled.png is a PNG whose @2x name, which
# Qt also opens on a screen scaled above 1, is a FIFO.
HOME = Path(os.environ["HOME"])
USER_ICONS = HOME / "tray-icons"
USER_ICONS.mkdir(exist_ok=True)
ROOT_ICONS = Path(os.environ["FOAMY_TRAY_ROOT_ICONS"])
ROOT_ICONS.mkdir(exist_ok=True)
SCALED_ICON_2X = ROOT_ICONS / "scaled@2x.png"
SWAP_ICON = ROOT_ICONS / "swap.png"
WATCHED_ICONS = {
    GLYPH_ICON: "/org/foamy/Steam",
    PATH_ICON: "/org/foamy/PathIcon",
    DIR_ICON: "/org/foamy/DirIcon",
    SCALED_ICON_2X: "/org/foamy/FileIcon/scaled@2x.png",
}
for icon in WATCHED_ICONS:
    if not icon.exists():
        os.mkfifo(icon)


def watch_icon(fifo, owner):
    # Returns once a reader opens the FIFO. The reader's read then waits
    # until this end is closed, so the open is logged before it goes on.
    fd = os.open(fifo, os.O_WRONLY)
    with events_file.open("a") as out:
        out.write(f"{owner} - icon opened\n")
    empty = fifo.with_suffix(".tmp")
    empty.write_bytes(b"")
    empty.replace(fifo)
    os.close(fd)


# tests/runtime.py's theme icon, sent again as a menu entry's icon-data.
THEME_PNG = Path(os.environ["XDG_DATA_HOME"]) / "icons/hicolor/16x16/apps/foamy-theme-icon.png"


def padded_png(png, size):
    """`png` grown to `size` bytes by a text chunk before its end; it still decodes."""
    data = b"Comment\0" + b" " * (size - len(png) - 12 - 8)
    chunk = struct.pack(">I", len(data)) + b"tEXt" + data + struct.pack(">I", zlib.crc32(b"tEXt" + data))
    return png[:-12] + chunk + png[-12:]


# The WARP-like app's regular icons, a folder named like one, and a PNG one
# byte over the tray's limit (TrayModel.ICON_FILE_BYTES, 262144 bytes). The
# stand-in for stat acts on a "held-", "kill-" or "flood-" file by its name
# (tests/runtime.py).
(USER_ICONS / "disconnected.png").write_bytes(THEME_PNG.read_bytes())
for name in (
    "disconnected.png",
    "connected.png",
    "foamy-symbolic",
    "scaled.png",
    "swap.png",
    "turn-b.png",
    "nostart-1.png",
    "next-1.png",
    "held-1.png",
    "held-forever.png",
    "held-a1.png",
    "held-a2.png",
    "kill-1.png",
    "flood-1.png",
):
    (ROOT_ICONS / name).write_bytes(THEME_PNG.read_bytes())
(ROOT_ICONS / "folder.png").mkdir(exist_ok=True)
(ROOT_ICONS / "large.png").write_bytes(padded_png(THEME_PNG.read_bytes(), 262144 + 1))
# A symlink to a PNG in the same folder: where it points can change.
if not (ROOT_ICONS / "link.png").is_symlink():
    (ROOT_ICONS / "link.png").symlink_to("disconnected.png")


def swap_for_fifo():
    """Replace swap.png, which the tray has drawn, by a watched FIFO."""
    fifo = SWAP_ICON.with_suffix(".fifo")
    os.mkfifo(fifo)
    fifo.replace(SWAP_ICON)
    threading.Thread(target=watch_icon, args=(SWAP_ICON, "/org/foamy/FileIcon/swap.png"), daemon=True).start()
    with events_file.open("a") as out:
        out.write("swapped swap.png\n")


# A timeout ahead of the real one on the shell's PATH that cannot start:
# its interpreter does not exist, so the tray's check fails to start.
BROKEN_TIMEOUT = Path(os.environ["FOAMY_TRAY_BIN"]) / "timeout"


def break_timeout(broken):
    if broken and not BROKEN_TIMEOUT.exists():
        BROKEN_TIMEOUT.write_text("#!/nonexistent/interpreter\n")
        BROKEN_TIMEOUT.chmod(0o755)
    elif not broken and BROKEN_TIMEOUT.exists():
        BROKEN_TIMEOUT.unlink()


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
        commands=False,
    ):
        super().__init__(bus, path)
        self.path = path
        self.item_id = item_id
        self.title = title
        self.tooltip = tooltip
        self.icon_name = icon_name
        self.icon_theme_path = icon_theme_path
        # False for an app that sends no in-memory icon (an empty IconPixmap).
        self.pixmap = pixmap
        # Where the file lives that the status line names after the status.
        self.icon_dir = icon_dir
        # The app whose line also carries "swap" and "no-timeout".
        self.commands = commands
        self.line = line
        # The item's exported Menu, or None for an app without a DBusMenu.
        self.menu_path = menu.path if menu else None
        self.status = "Passive"
        self.registered = False

    @dbus.service.method(PROPS, in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface):
        props = {
            "Category": "ApplicationStatus",
            "Id": self.item_id,
            "Title": self.title,
            "Status": self.status,
            "IconName": self.icon_name,
            "IconPixmap": PIXMAP if self.pixmap else dbus.Array([], signature="(iiay)"),
            "ItemIsMenu": False,
            "ToolTip": dbus.Struct(("", dbus.Array([], signature="(iiay)"), self.tooltip, ""), signature="sa(iiay)ss"),
        }
        # An app without a DBusMenu has no Menu property.
        if self.menu_path:
            props["Menu"] = dbus.ObjectPath(self.menu_path)
        # Where Quickshell looks for an IconName that the icon theme lacks.
        if self.icon_theme_path:
            props["IconThemePath"] = self.icon_theme_path
        return props

    @dbus.service.method(PROPS, in_signature="ss", out_signature="v")
    def Get(self, interface, key):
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

    @dbus.service.signal(SNI, signature="s")
    def NewStatus(self, status):
        pass

    @dbus.service.signal(SNI, signature="")
    def NewIcon(self):
        pass

    def poll(self):
        if not self.registered:
            try:
                watcher = bus.get_object("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher")
                watcher.RegisterStatusNotifierItem(self.path, dbus_interface="org.kde.StatusNotifierWatcher")
                self.registered = True
            except dbus.DBusException:
                return True
        lines = status_file.read_text().split("\n") if status_file.exists() else []
        fields = lines[self.line].split() if len(lines) > self.line else []
        status = fields[0] if fields else "Passive"
        # Commands come first, so the check of the file named next meets
        # them; the icon changes before the status, so the app shows with it.
        if self.commands:
            break_timeout(fields[2:3] == ["no-timeout"])
            if fields[2:3] == ["swap"] and not SWAP_ICON.is_fifo():
                swap_for_fifo()
        if self.icon_dir and len(fields) > 1 and str(self.icon_dir / fields[1]) != self.icon_name:
            self.icon_name = str(self.icon_dir / fields[1])
            self.NewIcon()
        if status != self.status:
            self.status = status
            self.NewStatus(status)
        return True


# Menu icons: "Open window" names a FIFO by absolute path, "Quit" names one
# through the menu's IconThemePath fallback, "Stations" is a plain theme name.
first_menu = Menu(
    "/org/foamy/One/Menu",
    "/org/foamy/One",
    [
        (1, {"label": "Open window", "icon-name": str(FIFOS / "fifo.png")}, []),
        (2, {"type": "separator"}, []),
        (
            3,
            {"label": "Stations", "icon-name": "foamy-theme-icon"},
            [
                (31, {"label": "Radio A", "toggle-type": "radio", "toggle-state": 0}, []),
                (32, {"label": "Radio B", "toggle-type": "radio", "toggle-state": 1}, []),
            ],
        ),
        # A label with line breaks: the row must still draw one line.
        (4, {"label": "Offline mode\nsecond line\nthird line", "enabled": False}, []),
        (5, {"label": "Quit", "icon-name": "foamy-fifo"}, []),
    ],
    icon_theme_path=[str(FIFOS)],
)
second_menu = Menu(
    "/org/foamy/Two/Menu",
    "/org/foamy/Two",
    [
        # An in-memory icon (icon-data), as most toolkits send, and a label
        # with markup, which the menu must draw as plain text.
        (1, {"label": "<b>Second</b> action", "icon-data": dbus.ByteArray(THEME_PNG.read_bytes())}, []),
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
    Item("/org/foamy/One", "foamy-test", "Test app", 0, first_menu),
    # An oversized, multi-line tooltip title with markup, as any app may send.
    Item(
        "/org/foamy/Two", "foamy-second", "Second app", 1, second_menu, "<b>Second</b> " + "A" * 20000 + "\nline" * 60
    ),
    Item("/org/foamy/Spotify", "spotify-client", "spotify", 2, spotify_menu),
    Item("/org/foamy/Plain", "foamy-plain", "Plain app", 3, None),
    Item("/org/foamy/Steam", "steam", "Steam", 4, steam_menu, icon_name=str(GLYPH_ICON)),
    # Tray icons that name a file: by its path, and by a name that only the
    # app's own icon directory (IconThemePath) has.
    Item("/org/foamy/PathIcon", "foamy-path-icon", "Path icon app", 5, None, icon_name=str(PATH_ICON)),
    Item(
        "/org/foamy/DirIcon",
        "foamy-dir-icon",
        "Icon directory app",
        6,
        None,
        icon_name=DIR_ICON.name,
        icon_theme_path=str(FIFOS),
    ),
    # Like Cloudflare WARP on a real session: its tray icon is only the path
    # of a file (no IconThemePath, no IconPixmap), and it switches files.
    Item(
        "/org/foamy/FileIcon",
        "foamy-file-icon",
        "File icon app",
        7,
        None,
        icon_name=str(USER_ICONS / "disconnected.png"),
        pixmap=False,
        icon_dir=HOME,
        commands=True,
    ),
    # A WARP app (matched by its title): the tray shows connected.png in
    # place of its attention icon, which has no file here.
    Item(
        "/org/foamy/Warp",
        "foamy-warp",
        "warp-taskbar",
        8,
        None,
        icon_name=str(ROOT_ICONS / "attention.png"),
        pixmap=False,
        icon_dir=HOME,
    ),
]
for icon, owner in WATCHED_ICONS.items():
    threading.Thread(target=watch_icon, args=(icon, owner), daemon=True).start()
for item in items:
    GLib.timeout_add(50, item.poll)
GLib.MainLoop().run()

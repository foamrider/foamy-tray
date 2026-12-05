"""App-drawn menu lookup on a private session bus, with fixture coordinates."""

import json
import os
from pathlib import Path
import runpy
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import dbus
import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

THIS = Path(__file__).resolve()
HELPER = THIS.parents[1] / "app-menu.py"
WATCHER = "org.kde.StatusNotifierWatcher"
SNI = "org.kde.StatusNotifierItem"
SERVICE = "org.foamy.AppMenuFixture"
FIRST = SERVICE
SECOND = SERVICE + "/Another"
PYTHON = "/usr/bin/python3"


def serve(root, peer=False):
    if os.environ["DBUS_SESSION_BUS_ADDRESS"] != f"unix:path={root}/bus":
        raise RuntimeError("fixture requires its own bus")
    DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()
    if not peer:
        bus.request_name(WATCHER)
    bus.request_name(SERVICE + ".Peer" if peer else SERVICE)

    class Endpoint(dbus.service.Object):
        def __init__(self, path):
            super().__init__(bus, path)
            self.path = path

        @dbus.service.method(
            dbus.PROPERTIES_IFACE, in_signature="ss", out_signature="v", async_callbacks=("reply", "error")
        )
        def Get(self, interface, key, reply, error):
            data = json.loads((root / "fixture").read_text())
            if (self.path, interface, key) == ("/StatusNotifierWatcher", WATCHER, "RegisteredStatusNotifierItems"):
                reply(dbus.Array(data["items"], signature="s"))
                return
            if (interface, key) != (SNI, "Id"):
                raise ValueError("only Id may be queried")
            value = data[self.path]
            if value == "wait":
                print("waiting", flush=True)
                value = sys.stdin.readline().strip()
            if value == "no-reply":
                return
            if value is None:
                error(dbus.DBusException("unavailable", name="org.freedesktop.DBus.Error.UnknownProperty"))
                return
            reply(value)

        @dbus.service.method(SNI, in_signature="ii", out_signature="")
        def ContextMenu(self, x, y):
            with (root / "menus").open("a") as out:
                print(self.path, int(x), int(y), file=out)

    endpoints = [Endpoint(path) for path in ("/StatusNotifierWatcher", "/StatusNotifierItem", "/Another")]
    print(bus.get_unique_name() if peer else "ready", flush=True)
    GLib.MainLoop().run()
    for endpoint in endpoints:
        endpoint.remove_from_connection()


def run_helper(root, wanted, helper):
    # Run the shipped entry point, including all limits, while mapping only
    # its two display queries to fixture programs. Never contact a display.
    original = subprocess.Popen

    def start(argv, **kwargs):
        tools = {"/usr/bin/hyprctl": root / "hyprctl", "/usr/bin/xrandr": root / "xrandr"}
        return original([tools[argv[0]], *argv[1:]], **kwargs)

    sys.argv = [str(helper), wanted]
    with patch.object(subprocess, "Popen", start):
        runpy.run_path(str(helper), run_name="__main__")


def stop(proc):
    proc.kill()
    proc.wait(timeout=3)
    if proc.stdin:
        proc.stdin.close()
    if proc.stdout:
        proc.stdout.close()


def line_from(proc):
    if not select.select([proc.stdout], [], [], 3)[0]:
        raise AssertionError("fixture did not reach the expected operation")
    return proc.stdout.readline().strip()


class MenuTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        directory = tempfile.TemporaryDirectory()
        cls.addClassCleanup(directory.cleanup)
        cls.root = Path(directory.name)
        cls.env = {
            "DBUS_SESSION_BUS_ADDRESS": f"unix:path={cls.root}/bus",
            "HOME": str(cls.root),
            "XDG_RUNTIME_DIR": str(cls.root),
            "PATH": str(cls.root),
            "LC_ALL": "C.UTF-8",
        }
        daemon = subprocess.Popen(
            [
                "/usr/bin/dbus-daemon",
                "--session",
                "--nofork",
                "--address=" + cls.env["DBUS_SESSION_BUS_ADDRESS"],
                "--print-address=1",
            ],
            env=cls.env,
            stdout=subprocess.PIPE,
            text=True,
        )
        cls.addClassCleanup(stop, daemon)
        if not line_from(daemon).startswith(cls.env["DBUS_SESSION_BUS_ADDRESS"]):
            raise RuntimeError("private bus did not start")
        # Only this private fixture executable is renamed to model the loader
        # names reported by /proc. Its D-Bus connection stays the same.
        cls.fixture_python = cls.root / "fixture-python"
        shutil.copyfile(PYTHON, cls.fixture_python)
        cls.fixture_python.chmod(0o700)
        cls.service = subprocess.Popen(
            [str(cls.fixture_python), "-I", str(THIS), "serve", str(cls.root)],
            env=cls.env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
        )
        cls.addClassCleanup(stop, cls.service)
        if line_from(cls.service) != "ready":
            raise RuntimeError("fixture did not start")
        for name, script in {
            "omarchy-tray-context-menu": 'echo called > "$HOME/stock-called"; exit 1',
            "hyprctl": 'exec /usr/bin/cat "$HOME/$1"',
            "xrandr": 'exec /usr/bin/cat "$HOME/outputs"',
        }.items():
            path = cls.root / name
            path.write_text("#!/bin/sh\n" + script + "\n")
            path.chmod(0o700)

    def setUp(self):
        self.menus = self.root / "menus"
        self.menus.write_text("")
        (self.root / "cursorpos").write_text('{"x":-660,"y":110}')
        (self.root / "monitors").write_text(
            json.dumps(
                [
                    {"x": -720, "y": 10, "height": 1080, "width": 1920, "scale": 1.5, "transform": 1, "name": "DP-1"},
                ]
            )
        )
        (self.root / "outputs").write_text("Monitors: 1\n 0: +DP-1 1440/300x2560/500+100+50 DP-1\n")
        self.fixture()

    def fixture(self, items=(FIRST, SECOND), first="wine-test", second="other"):
        (self.root / "fixture").write_text(
            json.dumps({"items": items, "/StatusNotifierItem": first, "/Another": second})
        )

    def launch(self, wanted, confirm=True):
        proc = subprocess.Popen(
            [PYTHON, "-I", str(THIS), "run", str(self.root), wanted, str(HELPER)],
            env=self.env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
        )
        self.addCleanup(stop, proc)
        if confirm:
            print("open", file=proc.stdin, flush=True)
        return proc

    def check_menu(self, wanted, expected):
        self.menus.write_text("")
        result = self.launch(wanted).wait(timeout=12)
        self.assertEqual(result, 0 if expected else 1, f"exit {result}, expected menu {expected!r}")
        self.assertEqual(self.menus.read_text(), expected)
        self.assertFalse((self.root / "stock-called").exists(), "stock scanner was executed")

    def test_selected_path_and_rotated_scaled_pointer(self):
        self.check_menu("wine-test", "/StatusNotifierItem 220 250\n")
        self.check_menu("other", "/Another 220 250\n")
        (self.root / "outputs").write_text("Monitors: 0\n")
        self.check_menu("other", "/Another 0 0\n")

    def test_duplicate_missing_silent_and_wine_identity(self):
        self.fixture(second="wine-test")
        self.check_menu("wine-test", "")
        self.check_menu("absent", "")
        self.fixture(second=None)  # The fixture's live Python process rules out Wine.
        self.check_menu("wine-test", "/StatusNotifierItem 220 250\n")
        self.fixture(second="no-reply")
        self.check_menu("wine-test", "/StatusNotifierItem 220 250\n")
        self.fixture(items=(FIRST, "org.foamy.Unowned"))
        self.check_menu("wine-test", "/StatusNotifierItem 220 250\n")
        self.fixture(items=(FIRST, "org.foamy.Unowned"), first="native")
        self.check_menu("native", "/StatusNotifierItem 220 250\n")

    def test_live_unknown_peer_blocks_native_id(self):
        for unknown in (None, "no-reply", ""):
            with self.subTest(unknown=unknown):
                self.fixture(first="native", second=unknown)
                self.check_menu("native", "")

    def start_peer(self):
        peer = subprocess.Popen(
            [PYTHON, "-I", str(THIS), "peer", str(self.root)], env=self.env, stdout=subprocess.PIPE, text=True
        )
        self.addCleanup(stop, peer)
        return peer, line_from(peer)

    def test_reconnect_between_lookup_and_confirmation(self):
        old, owner = self.start_peer()
        self.fixture(items=[SERVICE + ".Peer"], first="native")
        pending = self.launch("native", confirm=False)
        self.assertEqual(line_from(pending), "ready")
        self.assertEqual(self.menus.read_text(), "")
        old.terminate()
        old.wait(timeout=3)
        _, replacement = self.start_peer()
        self.assertNotEqual(owner, replacement)
        print("open", file=pending.stdin, flush=True)
        self.assertEqual(pending.wait(timeout=3), 1)
        self.assertEqual(self.menus.read_text(), "")
        # A stale unique registration cannot make the new native item ambiguous.
        self.fixture(items=[owner, SERVICE + ".Peer"], first="native")
        self.check_menu("native", "/StatusNotifierItem 220 250\n")

    def test_silent_loader_identities(self):
        self.fixture(second=None)
        for exe in (
            "wine",
            "wine64",
            "wine-preloader",
            "wine64-preloader (deleted)",
            "FEXInterpreter",
            "box64",
            "box86",
        ):
            with self.subTest(exe=exe):
                renamed = self.fixture_python.rename(self.root / exe)
                try:
                    self.check_menu("wine-test", "")
                finally:
                    renamed.rename(self.fixture_python)

    def test_late_match_and_duplicate(self):
        self.fixture(items=[SECOND] * 63 + [FIRST])
        self.check_menu("wine-test", "/StatusNotifierItem 220 250\n")
        self.fixture(items=[FIRST] + [SECOND] * 62 + [FIRST])
        self.check_menu("wine-test", "")

    def test_limits_refuse_incomplete_lookup(self):
        for items in ([FIRST] + [SECOND] * 64, [FIRST, "invalid service"], [FIRST, SECOND + "/bad-path"]):
            with self.subTest(items=len(items)):
                self.fixture(items=items)
                self.check_menu("wine-test", "")
        self.fixture(second="a" * 2048)
        self.check_menu("wine-test", "")
        self.fixture()
        (self.root / "cursorpos").write_text('{"x":0,"y":0}' + " " * 1024)
        self.check_menu("wine-test", "")

    def test_cancel_reaps_coordinate_reader(self):
        tool = self.root / "hyprctl"
        original = tool.read_bytes()
        self.addCleanup(tool.write_bytes, original)
        tool.write_text(
            "#!/usr/bin/python3 -I\nimport socket, sys\n"
            "s = socket.socket(socket.AF_UNIX)\ns.connect(sys.argv[0] + '.socket')\ns.recv(1)\n"
        )
        with socket.socket(socket.AF_UNIX) as listener:
            listener.settimeout(3)
            listener.bind(str(tool) + ".socket")
            listener.listen()
            pending = self.launch("wine-test")
            conn, _ = listener.accept()
            with conn:
                pending.send_signal(signal.SIGHUP)
                self.assertNotEqual(pending.wait(timeout=2), 0)
                conn.settimeout(1)
                self.assertEqual(conn.recv(1), b"", "coordinate reader survived cancellation")
        self.assertEqual(self.menus.read_text(), "")

    def test_capability_and_id_boundary(self):
        for wanted in ("", "a\n", "a" * 256, "🙂" * 128):
            with self.subTest(wanted=wanted):
                self.fixture(first=wanted)
                self.check_menu(wanted, "")
        self.fixture(first="🙂" * 127 + "a")
        self.check_menu("🙂" * 127 + "a", "/StatusNotifierItem 220 250\n")
        self.fixture()
        marker = self.root / "omarchy-tray-context-menu"
        marker.chmod(0o600)
        self.addCleanup(marker.chmod, 0o700)
        self.assertEqual(self.launch("wine-test").wait(timeout=3), 127)
        self.assertEqual(self.menus.read_text(), "/StatusNotifierItem 220 250\n")

    def test_cancel_before_reply_then_replace(self):
        self.fixture(items=[FIRST], first="wait")
        pending = self.launch("wine-test")
        self.assertEqual(line_from(self.service), "waiting")
        pending.send_signal(signal.SIGHUP)
        self.assertEqual(pending.wait(timeout=2), -signal.SIGHUP)
        print("wine-test", file=self.service.stdin, flush=True)
        self.fixture()
        self.assertEqual(self.launch("other").wait(timeout=12), 0)
        self.assertEqual(self.menus.read_text(), "/Another 220 250\n")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] in ("serve", "peer"):
        serve(Path(sys.argv[2]), peer=sys.argv[1] == "peer")
    elif len(sys.argv) == 5 and sys.argv[1] == "run":
        run_helper(Path(sys.argv[2]), sys.argv[3], Path(sys.argv[4]))
    else:
        unittest.main()

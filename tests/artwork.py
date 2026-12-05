"""Exercise status-only artwork changes and silent-peer recovery on two offscreen tray widgets."""

import json
import os
from pathlib import Path
import subprocess
import sys

import dbus
import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

PLUGIN = Path(__file__).resolve().parents[1]
KIT = Path(os.environ.get("FOAMY_KIT", Path.home() / "GitHub/Personal/foamy-kit"))
sys.path.insert(0, str(KIT / "preview"))
import harness

SNI = "org.kde.StatusNotifierItem"
WATCHER = "org.kde.StatusNotifierWatcher"
PATH = "/StatusNotifierItem"
RED = [204, 18, 21]
BLUE = [24, 65, 197]


def pixmap(rgb):
    return dbus.Array([(1, 1, dbus.ByteArray(bytes((255, *rgb))))] if rgb else [], signature="(iiay)")


class Item(dbus.service.Object):
    def __init__(self, address, item_id, attention=None):
        self.bus = dbus.bus.BusConnection(address)
        super().__init__(self.bus, PATH)
        self.item_id = item_id
        self.status = "Active"
        self.color = RED
        self.attention = attention
        self.hold_frame = False
        self.release_frame = None
        self.silent = False
        self.silent_reads = 0
        self.frame_reads = []
        self.readers = set()
        self.bus.call_blocking(
            WATCHER, "/StatusNotifierWatcher", WATCHER, "RegisterStatusNotifierItem", "s", (PATH,), timeout=1
        )

    @dbus.service.method(dbus.PROPERTIES_IFACE, in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface):
        return {
            "Id": self.item_id,
            "Title": self.item_id,
            "Category": "ApplicationStatus",
            "Status": self.status,
            "IconPixmap": pixmap(self.color),
            "AttentionIconPixmap": pixmap(self.attention),
        }

    @dbus.service.method(
        dbus.PROPERTIES_IFACE,
        in_signature="ss",
        out_signature="v",
        async_callbacks=("reply", "error"),
        sender_keyword="sender",
    )
    def Get(self, interface, key, sender, reply, error):
        if self.silent and key == "Id":
            self.silent_reads += 1
            return
        # A helper pins Id and frame to this endpoint using its own connection.
        if key == "Id":
            self.readers.add(sender)
        elif sender in self.readers and key in ("IconPixmap", "AttentionIconPixmap"):
            self.frame_reads.append(key)
            if self.hold_frame:
                self.release_frame = lambda: reply(self.GetAll(interface)[key])
                return
        props = self.GetAll(interface)
        if key in props:
            reply(props[key])
        else:
            error(dbus.DBusException(name="org.freedesktop.DBus.Error.UnknownProperty"))

    @dbus.service.signal(SNI, signature="s")
    def NewStatus(self, status):
        pass

    @dbus.service.signal(SNI, signature="")
    def NewIcon(self):
        pass


def exercise(run):
    run.start()
    address = run.env["DBUS_SESSION_BUS_ADDRESS"]
    if not address.startswith(f"unix:path={run.sockets}/"):
        raise RuntimeError("private session bus unavailable")
    bus = dbus.bus.BusConnection(address)
    if not harness.wait_for(lambda: bus.name_has_owner(WATCHER)):
        raise RuntimeError("private tray watcher unavailable")
    sockets = Path(run.env["XDG_RUNTIME_DIR"]) / "quickshell/by-id"
    (instance,) = sockets.iterdir()

    def wait(item, predicate, message):
        def observed():
            context = GLib.MainContext.default()
            while context.pending():
                context.iteration(False)
            response = subprocess.run(
                ["qs", "ipc", "-i", instance.name, "call", "artwork", "state", item.item_id],
                env=run.env,
                capture_output=True,
                text=True,
                timeout=2,
                check=True,
            )
            state = json.loads(response.stdout)
            return predicate(state["frames"], state["busy"])

        if not harness.wait_for(observed, timeout=5):
            raise AssertionError(message)

    def shows(item, color, message):
        wait(item, lambda frames, busy: frames == [color, color] and not busy, message)

    target = Item(address, "ordinary", BLUE)
    cached = Item(address, "steam")
    shows(target, RED, "both tray widgets should display the normal frame")
    shows(cached, RED, "cached item should have a normal frame")

    def check_pending(frames):
        assert frames == [RED, RED], ("both bars must keep the last frame until the new frame arrives", frames)
        return True

    target.hold_frame = True
    target.color = BLUE
    target.NewIcon()
    wait(
        target,
        lambda frames, busy: target.release_frame is not None and busy and check_pending(frames),
        "the rendered icon must keep its last frame while the replacement is being read",
    )
    target.hold_frame = False
    target.release_frame()
    shows(target, BLUE, "both bars should display the replacement frame")
    target.color = RED
    target.NewIcon()
    shows(target, RED, "the normal artwork should refresh again")
    target.frame_reads.clear()
    target.status = "NeedsAttention"
    target.NewStatus(target.status)
    shows(target, BLUE, "both tray widgets should switch to the attention frame on status alone")
    assert target.frame_reads == ["AttentionIconPixmap"], target.frame_reads
    target.status = "Active"
    target.NewStatus(target.status)
    shows(target, RED, "both tray widgets should restore the normal frame on status alone")
    cached.status = "NeedsAttention"
    cached.NewStatus(cached.status)
    wait(
        cached,
        lambda frames, busy: frames == [RED, RED] and not busy and "AttentionIconPixmap" in cached.frame_reads,
        "missing attention pixels should fall back to normal pixels on both widgets",
    )

    peer = Item(address, "silent-peer")
    shows(peer, RED, "the peer must be known to the tray before it becomes silent")
    peer.silent = True
    cached.frame_reads.clear()
    target.color = BLUE
    target.NewIcon()
    wait(
        target,
        lambda frames, busy: peer.silent_reads and frames == [None, None] and not busy,
        "a live silent peer should prevent the helper from using an unverified Id",
    )
    peer.bus.close()
    shows(target, BLUE, "removing the silent peer should restore the frame without a new icon signal")
    shows(cached, RED, "removing the silent peer should preserve successful frames")
    assert not cached.frame_reads, cached.frame_reads


def main():
    DBusGMainLoop(set_as_default=True)
    scene = (PLUGIN / "tests/qml/Artwork.qml").read_text()
    for host in harness.available_hosts(what="tray artwork"):
        with harness.Run(host, scene, plugin=PLUGIN) as run:
            try:
                exercise(run)
            finally:
                run.stop()
                if run.failures() or run.host_commands():
                    raise RuntimeError(run.log)
            print(f"PASS tray artwork, Omarchy {host}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

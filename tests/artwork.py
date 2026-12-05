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
    def __init__(self, address, item_id, attention=None, *, stall_initial=False, bus=None, path=PATH):
        self.bus = bus or dbus.bus.BusConnection(address)
        super().__init__(self.bus, path)
        self.item_id = item_id
        self.status = "Active"
        self.color = RED
        self.attention = attention
        self.hold_frame = False
        self.release_frame = None
        self.stall_initial = stall_initial
        self.initial_reads = 0
        self.silent = stall_initial
        self.silent_reads = 0
        self.frame_reads = []
        self.readers = set()
        self.bus.call_blocking(
            WATCHER, "/StatusNotifierWatcher", WATCHER, "RegisterStatusNotifierItem", "s", (path,), timeout=1
        )

    def properties(self):
        return {
            "Id": self.item_id,
            "Title": self.item_id,
            "Category": "ApplicationStatus",
            "Status": self.status,
            "IconPixmap": pixmap(self.color),
            "AttentionIconPixmap": pixmap(self.attention),
        }

    @dbus.service.method(
        dbus.PROPERTIES_IFACE, in_signature="s", out_signature="a{sv}", async_callbacks=("reply", "error")
    )
    def GetAll(self, interface, reply, error):
        self.initial_reads += 1
        if not self.stall_initial:
            reply(self.properties())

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
                self.release_frame = lambda: reply(self.properties()[key])
                return
        props = self.properties()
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

    def ipc(*args):
        return subprocess.run(
            ["qs", "ipc", "-i", instance.name, "call", "artwork", *args],
            env=run.env,
            capture_output=True,
            text=True,
            timeout=2,
            check=True,
        ).stdout

    def listeners():
        rules = bus.call_blocking(
            dbus.BUS_DAEMON_NAME,
            dbus.BUS_DAEMON_PATH,
            "org.freedesktop.DBus.Debug.Stats",
            "GetAllMatchRules",
            "",
            (),
            timeout=1,
        )
        return {name for name, matches in rules.items() if any(WATCHER in rule for rule in matches)}

    def wait(item, predicate, message):
        def observed():
            context = GLib.MainContext.default()
            while context.pending():
                context.iteration(False)
            state = json.loads(ipc("state", item.item_id))
            return state if predicate(state["frames"], state["busy"]) else None

        state = harness.wait_for(observed, timeout=5)
        if not state:
            raise AssertionError(message)
        return state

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

    host_listeners = listeners()

    def recover(stall_initial, subscribed):
        peer = Item(address, "silent-peer", stall_initial=stall_initial)
        if stall_initial:
            wait(
                peer, lambda frames, busy: peer.initial_reads, "Quickshell should request the peer's initial properties"
            )
        else:
            shows(peer, RED, "the peer must be known to the tray before it becomes silent")
            peer.silent = True
        before = target.color
        cached.frame_reads.clear()
        target.frame_reads.clear()
        target.color = BLUE if before == RED else RED
        target.NewIcon()
        settled = wait(
            target,
            lambda frames, busy: peer.silent_reads and not busy,
            "discovery should finish even while a registered peer is silent",
        )
        assert not target.frame_reads, "discovery must establish a unique Id before reading artwork"
        if stall_initial:
            assert sorted(settled["items"]) == ["ordinary", "steam"], settled["items"]
        if subscribed:
            wait(
                target,
                lambda frames, busy: peer.silent_reads >= 2 and not busy,
                "the post-subscription read should settle while the peer is still registered",
            )
            assert len(listeners() - host_listeners) == 1, "both bars must share one watcher connection"
        peer.bus.close()
        shows(target, target.color, "removing the silent peer should restore the frame without a new icon signal")
        assert settled["frames"] == [before, before], ("both bars must retain the last verified frame", settled)
        shows(cached, RED, "removing the silent peer should preserve successful frames")
        assert not cached.frame_reads, cached.frame_reads
        assert harness.wait_for(lambda: listeners() == host_listeners), "recovered bars must release their listener"

    # Disconnect both near setup and after the post-subscription read settles.
    recover(stall_initial=True, subscribed=False)
    recover(stall_initial=True, subscribed=True)
    recover(stall_initial=False, subscribed=True)

    recover_from_limit(address, target, wait, shows, listeners)

    peer = Item(address, "unloaded-peer", stall_initial=True)
    wait(peer, lambda frames, busy: peer.initial_reads, "the peer must be registered before refreshing")
    target.color = BLUE if target.color == RED else RED
    target.NewIcon()
    wait(target, lambda frames, busy: peer.silent_reads >= 2 and not busy, "the listener must be active before unload")
    assert len(listeners() - host_listeners) == 1
    ipc("hideBars")
    assert harness.wait_for(lambda: listeners() == host_listeners), "unloading both bars must release their listener"
    peer.bus.close()


def recover_from_limit(address, target, wait, shows, listeners):
    host_listeners = listeners()
    # A peer can push the watcher beyond the scan limit without ever reaching SystemTray.items.
    filler_bus = dbus.bus.BusConnection(address)
    fillers = [Item(address, f"passive-{i}", bus=filler_bus, path=f"/Passive/{i}") for i in range(62)]
    for filler in fillers:
        filler.status = "Passive"
    wait(target, lambda frames, busy: all(f.initial_reads for f in fillers), "passive items should be registered")
    peer = Item(address, "overflow-peer", stall_initial=True)
    wait(peer, lambda frames, busy: peer.initial_reads, "the 65th registration must remain unpublished")
    before = target.color
    target.frame_reads.clear()
    target.readers.clear()
    target.color = BLUE if before == RED else RED
    target.NewIcon()
    wait(target, lambda frames, busy: listeners() != host_listeners, "the overflow must wait for membership changes")
    shows(target, before, "an over-limit registry must preserve the last frame on both bars")
    assert not target.readers and not target.frame_reads
    peer.bus.close()

    # Service all 64 Get(Id) replies without adding a polling delay between bus messages.
    def read_frame():
        context = GLib.MainContext.default()
        while context.pending():
            context.iteration(False)
        return bool(target.frame_reads)

    assert harness.wait_for(read_frame, timeout=5, interval=0.001), "the target should receive a new artwork request"
    shows(target, target.color, "returning to 64 registrations must refresh both bars")
    assert harness.wait_for(lambda: listeners() == host_listeners), "recovery must close the shared watcher"
    filler_bus.close()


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

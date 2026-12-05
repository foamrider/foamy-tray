"""Print a base64 PNG from a registered SNI's ARGB bytes."""

import base64
import resource
import signal
import struct
import sys
import zlib

import dbus

ITEM_PATH = "/StatusNotifierItem"
WATCHER = "org.kde.StatusNotifierWatcher"
SNI = "org.kde.StatusNotifierItem"


def prop(bus, owner, path, interface, key):
    return bus.call_blocking(
        owner, path, dbus.PROPERTIES_IFACE, "Get", "ss", (interface, key), timeout=0.4, byte_arrays=True
    )


class RegistrationLimit(Exception):
    """Wait for a smaller registry before checking which app owns the icon."""


def registered_endpoint(bus, item_id):
    if not 1 <= len(item_id) <= 255 or any(ord(c) < 32 or 127 <= ord(c) <= 159 for c in item_id):
        raise ValueError("invalid tray ID")
    registrations = prop(
        bus, bus.get_name_owner(WATCHER), "/StatusNotifierWatcher", WATCHER, "RegisteredStatusNotifierItems"
    )
    if not isinstance(registrations, dbus.Array) or registrations.signature != "s":
        raise ValueError("invalid registrations")
    if len(registrations) > 64:
        raise RegistrationLimit
    endpoint = None
    for entry in registrations:
        if len(entry) > 1024:
            raise ValueError("oversized registration")
        service, slash, suffix = entry.partition("/")
        path = "/" + suffix if slash else ITEM_PATH
        dbus.validate_bus_name(service)
        dbus.validate_object_path(path)
        # The watcher can register a service or a connection and object path.
        # Pin the ID and pixmap reads to one connection and the exact same path.
        candidate = None
        try:
            candidate = service if service.startswith(":") else bus.get_name_owner(service)
            registered_id = prop(bus, candidate, path, SNI, "Id")
        except dbus.DBusException as error:
            # Ignore registrations that have disappeared or expose no SNI Id.
            if error.get_dbus_name() in (
                "org.freedesktop.DBus.Error.NameHasNoOwner",
                "org.freedesktop.DBus.Error.ServiceUnknown",
                "org.freedesktop.DBus.Error.UnknownObject",
                "org.freedesktop.DBus.Error.UnknownMethod",
                "org.freedesktop.DBus.Error.UnknownInterface",
                "org.freedesktop.DBus.Error.UnknownProperty",
            ):
                continue
            # A disconnect with a pending Get also returns NoReply. A live,
            # unresponsive peer still has an unknown identity.
            if (
                error.get_dbus_name() == "org.freedesktop.DBus.Error.NoReply"
                and candidate
                and not bus.name_has_owner(candidate)
            ):
                continue
            raise
        if registered_id == item_id:
            if endpoint is not None:
                raise ValueError("ambiguous tray ID")
            endpoint = (candidate, path)
    if endpoint is None:
        raise ValueError("tray item unavailable")
    return endpoint


def native_frames(bus, item_id, mode="normal"):
    endpoint = registered_endpoint(bus, item_id)
    if mode != "normal":
        try:
            frames = prop(bus, *endpoint, SNI, "AttentionIconPixmap")
        except dbus.DBusException as error:
            if error.get_dbus_name() not in (
                "org.freedesktop.DBus.Error.UnknownProperty",
                "org.freedesktop.DBus.Error.InvalidArgs",
            ):
                raise
        else:
            # Only a correctly typed empty list denotes absent artwork.
            if not (isinstance(frames, dbus.Array) and frames.signature == "(iiay)" and not frames):
                return frames
        if mode == "attention-only":
            raise ValueError("no attention pixmap")
    return prop(bus, *endpoint, SNI, "IconPixmap")


def encode(frames):
    if not isinstance(frames, dbus.Array) or frames.signature != "(iiay)" or not 1 <= len(frames) <= 16:
        raise ValueError("invalid pixmap list")
    for width, height, data in frames:
        if not (1 <= width <= 256 and 1 <= height <= 256 and len(data) == width * height * 4):
            raise ValueError("invalid pixmap dimensions or length")
    width, height, argb = max(frames, key=lambda f: min(f[0], f[1]))
    rgba = bytearray(len(argb))
    for channel in range(4):
        rgba[channel::4] = argb[(channel + 1) % 4 :: 4]

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    stride = width * 4
    rows = b"".join(b"\0" + rgba[i : i + stride] for i in range(0, len(rgba), stride))
    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
    return base64.b64encode(png).decode("ascii")


def watch_membership():
    from dbus.mainloop.glib import DBusGMainLoop
    from gi.repository import GLib

    bus = dbus.SessionBus(mainloop=DBusGMainLoop())
    loop = GLib.MainLoop()

    def changed(_value):
        print("changed", flush=True)

    for member in ("StatusNotifierItemRegistered", "StatusNotifierItemUnregistered"):
        bus.add_signal_receiver(changed, member, WATCHER, WATCHER, "/StatusNotifierWatcher")
    # The initial owner callback triggers a fresh read after both match rules
    # are installed. Later owner changes also replace the registration list.
    bus.watch_name_owner(WATCHER, changed)
    # Quickshell owns stdin. A shell exit must also release this subscription.
    GLib.io_add_watch(sys.stdin, GLib.PRIORITY_DEFAULT, GLib.IO_HUP, lambda *_: loop.quit())
    signal.alarm(0)
    loop.run()


if __name__ == "__main__":
    # libdbus buffers the reply before Python sees its signature. Bound this
    # reader before connecting. The optional GLib listener needs additional mapping space.
    watching = sys.argv[1:] == ["--watch-membership"]
    limit = (96 if watching else 48) << 20
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_AS, (limit, limit))
    signal.alarm(2)
    try:
        if watching:
            watch_membership()
            sys.exit(0)
        if len(sys.argv) != 3 or sys.argv[2] not in ("normal", "attention", "attention-only"):
            sys.exit(1)
        print(encode(native_frames(dbus.SessionBus(), sys.argv[1], sys.argv[2])))
    except dbus.DBusException as error:
        # A registered peer whose Id timed out may disappear while the icon stays unchanged.
        sys.exit(2 if error.get_dbus_name() == "org.freedesktop.DBus.Error.NoReply" else 1)
    except RegistrationLimit:
        sys.exit(2)
    except (ValueError, MemoryError):
        sys.exit(1)

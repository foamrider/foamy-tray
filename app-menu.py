"""Ask one registered StatusNotifierItem to draw its menu at the pointer."""

from contextlib import contextmanager
import json
import math
import os
import re
import resource
import select
import shutil
import signal
import subprocess
import sys
import time

from gi.repository import Gio, GLib

WATCHER = "org.kde.StatusNotifierWatcher"
SNI = "org.kde.StatusNotifierItem"
PROPERTIES = "org.freedesktop.DBus.Properties"
DAEMON = "org.freedesktop.DBus"
FLAGS = Gio.DBusCallFlags.NO_AUTO_START
MAX_ITEMS = 64
PARALLEL_IDS = 16
HYPRCTL = "/usr/bin/hyprctl"
XRANDR = "/usr/bin/xrandr"


def valid_id(value):
    return (
        0 < len(value) <= 255
        and len(value.encode("utf-16-le")) <= 510
        and not any(ord(c) < 32 or 127 <= ord(c) <= 159 for c in value)
    )


def daemon_call(bus, method, name, reply_type):
    reply = bus.call_sync(
        DAEMON, "/org/freedesktop/DBus", DAEMON, method, GLib.Variant("(s)", (name,)), None, FLAGS, 500, None
    )
    # Inspect the bounded serialized value before expanding it in Python.
    if reply.get_type_string() != reply_type or reply.get_size() > 256:
        raise ValueError("invalid bus daemon reply")
    return reply.unpack()[0]


def registrations(bus):
    reply = bus.call_sync(
        WATCHER,
        "/StatusNotifierWatcher",
        PROPERTIES,
        "Get",
        GLib.Variant("(ss)", (WATCHER, "RegisteredStatusNotifierItems")),
        GLib.VariantType.new("(v)"),
        FLAGS,
        1000,
        None,
    )
    entries = reply.get_child_value(0).get_variant()
    if entries.get_type_string() != "as" or entries.get_size() > 32 * 1024 or entries.n_children() > MAX_ITEMS:
        raise ValueError("invalid registration list")
    result = []
    for entry in entries.unpack():
        service, slash, suffix = entry.partition("/")
        path = "/" + suffix if slash else "/StatusNotifierItem"
        if (
            len(service) > 255
            or not Gio.dbus_is_name(service)
            or len(path) > 512
            or not GLib.Variant.is_object_path(path)
        ):
            raise ValueError("invalid registration")
        # Pin both the identity query and the final action to one connection.
        try:
            owner = service if Gio.dbus_is_unique_name(service) else daemon_call(bus, "GetNameOwner", service, "(s)")
        except GLib.Error as error:
            if Gio.DBusError.get_remote_error(error) != DAEMON + ".Error.NameHasNoOwner":
                raise
            continue
        result.append((owner, path))
    return result


def read_ids(bus, batch):
    # Give silent apps a shared timeout without starting a process per item.
    loop = GLib.MainLoop()
    pending = len(batch)
    values = [None] * len(batch)
    invalid = False

    def received(connection, result, index):
        nonlocal pending, invalid
        try:
            reply = connection.call_finish(result)
            if reply.get_type_string() != "(v)" or reply.get_size() > 1024:
                raise ValueError("invalid Id reply")
            value = reply.get_child_value(0).get_variant()
            if value.get_type_string() != "s":
                raise ValueError("invalid Id type")
            values[index] = value.get_string()
        except GLib.Error:
            pass  # find_item checks whether this unknown peer is still live.
        except (ValueError, MemoryError):
            invalid = True
        finally:
            pending -= 1
            if not pending:
                loop.quit()

    prop = GLib.Variant("(ss)", (SNI, "Id"))
    for index, (owner, path) in enumerate(batch):
        bus.call(owner, path, PROPERTIES, "Get", prop, None, FLAGS, 1000, None, received, index)
    loop.run()
    if invalid:
        raise ValueError("invalid Id reply")
    return values


def possible_wine(bus, owner):
    try:
        pid = daemon_call(bus, "GetConnectionUnixProcessID", owner, "(u)")
        exe = os.readlink(f"/proc/{pid}/exe").removesuffix(" (deleted)")
    except (GLib.Error, OSError):
        return True
    name = os.path.basename(exe)
    return (
        not name
        or name.startswith("FEX")
        or name in {"wine", "wine64", "wine-preloader", "wine64-preloader", "box64", "box86"}
    )


def find_item(bus, wanted):
    items = registrations(bus)
    match = None
    for start in range(0, len(items), PARALLEL_IDS):
        batch = items[start : start + PARALLEL_IDS]
        for item, value in zip(batch, read_ids(bus, batch), strict=True):
            if not value:
                owner, _ = item
                # A disconnect may surface as NoReply. Only the daemon can
                # distinguish that case from a live app with an unreadable Id.
                if not daemon_call(bus, "NameHasOwner", owner, "(b)"):
                    continue
                if not wanted.startswith("wine-") or possible_wine(bus, owner):
                    raise ValueError("unknown tray Id")
            if value == wanted:
                if match is not None:
                    raise ValueError("ambiguous tray Id")
                match = item
    if match is None:
        raise ValueError("missing tray Id")
    return match


@contextmanager
def reap_on_cancel():
    # Defer cancellation through spawn and wait. Even a direct signal during
    # Popen must leave the bounded display reader reaped before this job exits.
    cancelled = False

    def cancel(_signum, _frame):
        nonlocal cancelled
        cancelled = True

    previous = {sig: signal.signal(sig, cancel) for sig in (signal.SIGHUP, signal.SIGTERM, signal.SIGALRM)}
    try:
        yield
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)
    if cancelled:
        raise SystemExit(1)


def command_output(argv, limit):
    # The outer timeout owns this process group. Bound a single child and
    # its pipe as well, including a child that stops producing mid-response.
    end = time.monotonic() + 1
    with reap_on_cancel():
        try:
            child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        except FileNotFoundError:
            return b""
        with child, child.stdout:
            try:
                data = bytearray()
                while len(data) <= limit:
                    remaining = end - time.monotonic()
                    if remaining <= 0:
                        raise ValueError("coordinate query timed out")
                    readable, _, _ = select.select([child.stdout], [], [], remaining)
                    if not readable:
                        raise ValueError("coordinate query timed out")
                    part = os.read(child.stdout.fileno(), min(8192, limit + 1 - len(data)))
                    if not part:
                        return bytes(data) if child.wait(timeout=max(0, end - time.monotonic())) == 0 else b""
                    data.extend(part)
                raise ValueError("coordinate output too large")
            finally:
                child.kill()


def number(mapping, key):
    value = mapping[key]
    if type(value) not in (float, int) or not -(2**31) <= value < 2**31:
        raise ValueError("invalid coordinate")
    return value


def pointer():
    cursor_data = command_output([HYPRCTL, "cursorpos", "-j"], 1024)
    if not cursor_data:
        return 0, 0
    cursor = json.loads(cursor_data)
    cx, cy = number(cursor, "x"), number(cursor, "y")
    data = command_output([HYPRCTL, "monitors", "-j"], 128 * 1024)
    if not data:
        return 0, 0
    monitors = json.loads(data)
    if not isinstance(monitors, list) or len(monitors) > 64:
        raise ValueError("invalid monitors")
    for monitor in monitors:
        mx, my = number(monitor, "x"), number(monitor, "y")
        width, height = number(monitor, "width"), number(monitor, "height")
        scale, transform = number(monitor, "scale"), number(monitor, "transform")
        if min(width, height, scale) <= 0 or transform not in range(8):
            raise ValueError("invalid monitor geometry")
        if transform % 2:
            width, height = height, width
        logical_width = width / scale
        logical_height = height / scale
        if not math.isfinite(logical_width) or not math.isfinite(logical_height):
            raise ValueError("invalid monitor scale")
        if mx <= cx < mx + logical_width and my <= cy < my + logical_height:
            return xwayland_pointer(monitor["name"], logical_width, cx - mx, cy - my)
    return 0, 0


def xwayland_pointer(name, logical_width, dx, dy):
    geometry = command_output([XRANDR, "--listmonitors"], 16 * 1024)
    for line in geometry.decode().splitlines():
        fields = line.split()
        if len(fields) != 4 or fields[-1] != name:
            continue
        match = re.fullmatch(r"(\d{1,10})/\d+x\d+/\d+\+(\d{1,10})\+(\d{1,10})", fields[2], re.ASCII)
        if match:
            width, left, top = map(int, match.groups())
            ratio = width / logical_width
            point = (math.trunc(left + dx * ratio), math.trunc(top + dy * ratio))
            if not all(-(2**31) <= v < 2**31 for v in point):
                raise ValueError("coordinate out of range")
            return point
    return 0, 0


def main():
    # Keep the host's pointer conversion. Delegate to the host again once its
    # scanner bounds registrations, concurrent lookups and response sizes.
    if len(sys.argv) != 2 or not valid_id(sys.argv[1]):
        return 1
    if not shutil.which("omarchy-tray-context-menu"):
        return 127
    address = os.environ.get("DBUS_SESSION_BUS_ADDRESS")
    if not address:
        address = "unix:path=" + Gio.dbus_address_escape_value(os.path.join(os.environ["XDG_RUNTIME_DIR"], "bus"))
    bus = Gio.DBusConnection.new_for_address_sync(
        address,
        Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
        None,
        None,
    )
    owner, path = find_item(bus, sys.argv[1])
    point = pointer()
    # The widget must still own the click after lookup. Keep this exact
    # endpoint through confirmation, even if its well-known name moves.
    print("ready", flush=True)
    if sys.stdin.buffer.readline(5) != b"open\n":
        return 1
    bus.call_sync(
        owner,
        path,
        SNI,
        "ContextMenu",
        GLib.Variant("(ii)", point),
        GLib.VariantType.new("()"),
        FLAGS,
        1000,
        None,
    )
    return 0


if __name__ == "__main__":
    # GIO receives messages before Python can inspect their types or sizes.
    # Bound the whole lookup process, including native buffers and received FDs.
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_AS, (192 << 20, 192 << 20))
    resource.setrlimit(resource.RLIMIT_NOFILE, (64, 64))
    signal.alarm(9)
    try:
        sys.exit(main())
    except (
        ValueError,
        KeyError,
        TypeError,
        OverflowError,
        GLib.Error,
        OSError,
        MemoryError,
        RecursionError,
        subprocess.TimeoutExpired,
    ):
        sys.exit(1)

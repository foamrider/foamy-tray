#!/usr/bin/env python3
"""Offscreen integration test of Foamy Tray in the host's real bar (QML only).

  tests/runtime.py [--shots DIR] [--theme dark|light] [--plugin DIR] [--shell QML]

The kit selects the installed shell and any versioned host overrides.

Uses the foamy-kit harness (FOAMY_KIT, default ~/GitHub/Personal/foamy-kit):
temp HOME/XDG/runtime dirs, offscreen Qt, no Wayland/Hyprland variables. The
host's plugins/bar/Bar.qml is loaded with its PanelWindow swapped for
tests/qml/FakeBarWindow.qml; everything else is the host's code. Bar helper
commands (omarchy-bar …) resolve to no-op stubs, no host script or binary is
run. Each run gets the harness's private D-Bus session (foamy-kit 0.2.0):
synthetic apps (tests/status_notifier.py) provide tray items and
DBusMenus there, and the desktop's tray is never seen or touched.

FOAMY_TRAY_KEEP=1 keeps the run directory (log, events) after a pass.
--shots DIR writes composed 1920x1080 screens (wallpaper, bar, open menu
where the card's anchor puts it) and tight menu cards for the PR.
"""

import argparse
import ctypes
import os
from pathlib import Path
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
import zlib

PLUGIN = Path(__file__).resolve().parents[1]
KIT = Path(os.environ.get("FOAMY_KIT", Path.home() / "GitHub/Personal/foamy-kit"))
# Host commands the bar may run, as no-op stand-ins ahead of the harness's
# isolated PATH. Any other host command fails the run (Run.host_commands()).
STUBS = ("omarchy-bar", "omarchy-bar-text-color", "omarchy-shell", "omarchy", "hyprctl")
# Stand-in for Omarchy 4.6's omarchy-tray-context-menu, which asks an app
# without a DBusMenu to draw its own menu. It records its arguments in the
# events file; the helper-mode file makes it fail, hang until stopped, or
# hang and ignore SIGTERM.
FAKE_CONTEXT_MENU = """#!/bin/sh
[ "$(cat "$FOAMY_TRAY_HELPER_MODE")" = missing ] && exit 127
printf 'helper %s\\n' "$*" >> "$FOAMY_TRAY_EVENTS"
case $(cat "$FOAMY_TRAY_HELPER_MODE" 2>/dev/null) in
  delay|release)
    # The lock lets the test wait for the lookup and its children to leave,
    # even when unloading the widget destroys its Quickshell Process.
    exec 3>"$FOAMY_TRAY_HELPER_MODE.lock"
    flock -s 3
    trap '' TERM
    printf 'lookup ready %s\\n' "$1" >> "$FOAMY_TRAY_EVENTS"
    while [ "$(cat "$FOAMY_TRAY_HELPER_MODE")" = delay ]; do sleep 0.02; done
    exec /usr/bin/python3 -I "$FOAMY_TRAY_MENU_FIXTURE" "$FOAMY_TRAY_DISPLAY_TOOLS" "$FOAMY_TRAY_REAL_MENU" "$1"
    ;;
  fail) exit 1 ;;
  hang)
    trap 'kill "$pid"; printf "helper stopped\\n" >> "$FOAMY_TRAY_EVENTS"; exit 143' TERM
    sleep 60 &
    pid=$!
    wait "$pid"
    ;;
  stubborn)
    trap '' TERM
    exec sleep 60
    ;;
esac
"""
# Quickshell errors that mean the tray called something it must not, on top
# of the harness's markers: display() on an item without a DBusMenu, and an
# icon its provider could not load (it draws its "missing" tile instead, so
# an icon only counts as drawn without this warning).
TRAY_ERRORS = ("No menu present", "Could not load icon", 'Binding loop detected for property "window"')


def transform_bar(text):
    """Bar.qml with each `component X: PanelWindow {` built on FakeBarWindow.

    Only the window components' own top-level lines change: WlrLayershell
    lines go, `anchors {` becomes `windowAnchors {`, implicit sizes become
    requested sizes (a layer surface anchored to opposite edges spans them)."""
    out, window_indent, replaced = [], None, 0
    for line in text.splitlines():
        match = re.match(r"^(\s*)component (\w+): PanelWindow \{\s*$", line)
        if match:
            window_indent = len(match.group(1)) + 2
            replaced += 1
            out.append(f"{match.group(1)}component {match.group(2)}: FakeBarWindow {{")
            continue
        if window_indent is not None:
            if re.match(r"^\s{%d}\}\s*$" % (window_indent - 2), line):
                window_indent = None
            elif line.startswith(" " * window_indent) and not line.startswith(" " * (window_indent + 1)):
                stripped = line.strip()
                if stripped.startswith("WlrLayershell."):
                    continue
                if stripped == "anchors {":
                    line = line.replace("anchors {", "windowAnchors {")
                line = re.sub(r"^(\s*)implicitWidth:", r"\1requestedWidth:", line)
                line = re.sub(r"^(\s*)implicitHeight:", r"\1requestedHeight:", line)
        out.append(line)
    if replaced == 0:
        raise SystemExit("host Bar.qml changed shape: no PanelWindow component to replace")
    return "\n".join(out) + "\n"


def png(rgba, size=16):
    """A solid size x size RGBA PNG."""

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = b"".join(b"\0" + bytes(rgba) * size for _ in range(size))
    header = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def build_hostbar(host, dest):
    dest.mkdir()
    source = host / "plugins/bar"
    for path in sorted(source.iterdir()):
        if path.name != "Bar.qml":
            (dest / path.name).symlink_to(path, target_is_directory=path.is_dir())
    (dest / "Bar.qml").write_text(transform_bar((source / "Bar.qml").read_text()))
    for name in ("FakeBarWindow.qml", "FakeBarEdges.qml"):
        shutil.copyfile(PLUGIN / "tests/qml" / name, dest / name)


def compose(shots, line, theme):
    """FOAMY SHOT <name> <bar.png> <card.png|-> <x> <y> <barX> <barY>: a
    1920x1080 screen with the bar window and the card at its anchor rect."""
    from PIL import Image, ImageDraw

    name, bar_path, card_path, x, y, bar_x, bar_y = line.split()
    x, y, bar_x, bar_y = int(x), int(y), int(bar_x), int(bar_y)
    screen = Image.new("RGBA", (1920, 1080))
    top, bottom = ((214, 220, 228), (176, 186, 200)) if theme == "light" else ((24, 28, 38), (52, 58, 74))
    draw = ImageDraw.Draw(screen)
    for row in range(1080):
        t = row / 1079
        draw.line(
            [(0, row), (1919, row)], fill=tuple(int(a + (b - a) * t) for a, b in zip(top, bottom, strict=True)) + (255,)
        )
    bar = Image.open(bar_path).convert("RGBA")
    screen.alpha_composite(bar, (max(0, bar_x), max(0, bar_y)))
    if card_path != "-":
        card = Image.open(card_path).convert("RGBA")
        screen.alpha_composite(card, (max(0, x), max(0, y)))
        shutil.copyfile(card_path, shots / f"{name}.png")
    screen.convert("RGB").save(shots / f"{name}-screen.png")
    return name


def _unfilter_png_byte(filt, raw_byte, left, up, up_left):
    if filt == 1:
        return (raw_byte + left) & 0xFF
    if filt == 2:
        return (raw_byte + up) & 0xFF
    if filt == 3:
        return (raw_byte + ((left + up) >> 1)) & 0xFF
    if filt == 4:
        pred = left + up - up_left
        pa, pb, pc = abs(pred - left), abs(pred - up), abs(pred - up_left)
        base = left if pa <= pb and pa <= pc else (up if pb <= pc else up_left)
        return (raw_byte + base) & 0xFF
    return raw_byte


def icon_pixels(path, sample=(0.5, 0.5)):
    """Count visible pixels and sample a relative position in a Qt icon grab."""
    data = Path(path).read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path}: not a PNG")
    pos, width, height, color_type, idat = 8, 0, 0, -1, bytearray()
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos : pos + 8])
        chunk = data[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            width, height, depth, color_type, _, _, _ = struct.unpack(">IIBBBBB", chunk)
            if depth != 8 or color_type not in (2, 6):
                raise ValueError(f"{path}: unsupported PNG depth={depth} color_type={color_type}")
        elif kind == b"IDAT":
            idat.extend(chunk)
    channels = 3 if color_type == 2 else 4
    stride = width * channels
    centre = ()
    raw = zlib.decompress(bytes(idat))
    prev = bytearray(stride)
    visible = 0
    for row_index in range(height):
        offset = row_index * (1 + stride)
        filt = raw[offset]
        cur = bytearray(raw[offset + 1 : offset + 1 + stride])
        for x in range(stride):
            left = cur[x - channels] if x >= channels else 0
            up_left = prev[x - channels] if x >= channels else 0
            cur[x] = _unfilter_png_byte(filt, cur[x], left, prev[x], up_left)
        if row_index == int(height * sample[1]):
            i = int(width * sample[0]) * channels
            centre = tuple(cur[i : i + channels]) + (() if channels == 4 else (255,))
        visible += width if channels == 3 else sum(1 for a in range(3, stride, 4) if cur[a] > 0)
        prev = cur
    return visible, centre


def rendered_icon_problems(out_dir):
    """Check the software-rendered theme icon and both native ARGB frames."""
    grab = Path(out_dir) / "monochrome-icon.png"
    if not grab.is_file():
        return ["monochrome tray icon grab monochrome-icon.png was not written"]
    visible, _ = icon_pixels(grab)
    problems = [] if visible > 0 else ["monochrome tray icon rendered 0 visible pixels under software rendering"]
    for frame, expected in (("first", (125, 90, 210, 255)), ("second", (40, 160, 200, 128))):
        _, actual = icon_pixels(Path(out_dir) / f"password-{frame}.png")
        # Qt composites premultiplied pixels. Unpremultiplication can round RGB by one.
        if any(abs(a - b) > 1 for a, b in zip(actual, expected, strict=True)):
            problems.append(f"native 1Password {frame} centre pixel {actual}, expected {expected}")
    for frame, expected in (("first", (80, 100, 230, 255)), ("second", (200, 70, 65, 255))):
        _, actual = icon_pixels(Path(out_dir) / f"discord-{frame}.png")
        if actual != expected:
            problems.append(f"native Discord {frame} centre pixel {actual}, expected {expected}")
    return problems


def warp_contrast_problems(out_dir, package_icons):
    def luminance(pixel):
        rgb = [v / 255 for v in pixel[:3]]
        linear = [v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in rgb]
        return sum(c * weight for c, weight in zip(linear, (0.2126, 0.7152, 0.0722), strict=True))

    problems = []
    for name in package_icons:
        path = Path(out_dir) / f"warp-{name}"
        _, cloud = icon_pixels(path)
        # Sample the centre of the packaged cloud and the surface just above it.
        _, near = icon_pixels(path, (0.5, 0.33))
        low, high = sorted((luminance(cloud), luminance(near)))
        ratio = (high + 0.05) / (low + 0.05)
        if ratio < 3:
            problems.append(f"WARP {name} cloud contrast {ratio:.2f}:1 (expected at least 3:1)")
    return problems


def watch_client_icons(base):
    """An IN_OPEN watch on each client PNG detects even a read that Qt caches or discards."""
    folder = base / "client-icons"
    folder.mkdir()
    libc = ctypes.CDLL(None, use_errno=True)
    fd = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
    if fd < 0:
        raise OSError(ctypes.get_errno(), "inotify_init1")
    names = {}
    try:
        for name in (
            "menu-path.png",
            "foamy-menu-local",
            "glyph-icon.png",
            "password-overlay.png",
            "path-icon.png",
            "foamy-dir-icon",
            "connected.png",
            "disconnected.png",
            "attention.png",
            "attention_disconnected.png",
        ):
            path = folder / name
            path.write_bytes(png((220, 30, 20, 255)))
            watch = libc.inotify_add_watch(fd, os.fsencode(path), 0x20)  # IN_OPEN
            if watch < 0:
                raise OSError(ctypes.get_errno(), "inotify_add_watch", path)
            names[watch] = name
    except BaseException:
        os.close(fd)
        raise
    return fd, names


def client_icon_problems(fd, names):
    # A watch on a file delivers fixed-size events without a filename.
    try:
        data = os.read(fd, 65536)
    except BlockingIOError:
        return []
    return [
        f"unexpected client icon event: {names.get(watch, watch)} (mask {mask:#x})"
        for watch, mask, _, _ in struct.iter_unpack("iIII", data)
    ]


def run_host(harness, host_name, shots, theme, plugin, shell_path=PLUGIN / "tests/qml/Runtime.qml"):

    shell = Path(shell_path).read_text()
    run = harness.Run(
        host_name,
        shell,
        plugin=plugin,
        theme=theme,
        prefix=f"foamy-tray-runtime-{host_name}-",
        fakebin={name: "#!/bin/sh\nexit 0\n" for name in STUBS}
        | {"fixture-tray-menu": FAKE_CONTEXT_MENU, "omarchy-tray-context-menu": FAKE_CONTEXT_MENU},
    )
    build_hostbar(run.host, run.root / "hostbar")
    (run.base / "menu-image.png").write_bytes(png((90, 160, 255, 255)))
    status = run.base / "status"
    events = run.base / "events"
    helper_mode = run.base / "helper-mode"
    # The real delayed lookup runs on the private bus with no compositor.
    (run.base / "hyprctl").symlink_to("/usr/bin/false")
    status.write_text("Passive\n")
    events.write_text("")
    helper_mode.write_text("")
    raw = run.base / "raw-shots"
    raw.mkdir()
    run.env.update(
        {
            "FOAMY_TRAY_STATUS": str(status),
            "FOAMY_TRAY_MENU_FIXTURE": str(PLUGIN / "tests/app_menu_display.py"),
            "FOAMY_TRAY_DISPLAY_TOOLS": str(run.base),
            "FOAMY_TRAY_REAL_MENU": str(plugin.parent / "real-app-menu.py"),
            "FOAMY_TRAY_EVENTS": str(events),
            "FOAMY_TRAY_HELPER_MODE": str(helper_mode),
            "FOAMY_TRAY_THEME": theme,
            "FOAMY_TEST_WARP_PNGS": ",".join(
                name
                for name in ("connected.png", "disconnected.png")
                if (Path("/usr/lib/warp/data/flutter_assets/assets/tray_icons/pngs") / name).is_file()
            ),
            # Qt offscreen has no filesystem icon theme. The installed Noto Sans
            # font supplies named icons through Qt's font icon engine.
            "QS_ICON_THEME": "Noto Sans",
        }
    )
    if shots:
        run.env["FOAMY_TRAY_SHOTS"] = str(raw)
    # start() brings up the harness's private bus (and qs on it); the fixture
    # joins that bus and registers its items once qs's watcher is up.
    fixture = None
    watch_fd, client_icons = watch_client_icons(run.base)
    try:
        run.start()
        bus = run.env["DBUS_SESSION_BUS_ADDRESS"]
        # The harness keeps the private bus socket in the run's short socket
        # directory; without dbus-daemon the address is a dead one in run.base.
        if not bus.startswith(f"unix:path={run.sockets}/"):
            raise SystemExit("foamy-kit harness did not start a private D-Bus session")
        fixture = subprocess.Popen(
            [sys.executable, "-I", str(PLUGIN / "tests/status_notifier.py"), str(status), str(events)],
            env=dict(run.env, FOAMY_TRAY_PRIVATE_BUS=bus),
            start_new_session=True,
        )
        run.wait(timeout=120)
        check_problems = client_icon_problems(watch_fd, client_icons)
    finally:
        os.close(watch_fd)
        run.stop()
        if fixture is not None:
            os.killpg(fixture.pid, signal.SIGTERM)
            fixture.wait(timeout=5)
    host_commands = run.host_commands()
    render_problems = []
    if "FOAMY DONE" in run.log:
        render_problems = rendered_icon_problems(run.out)
        package_icons = run.env["FOAMY_TEST_WARP_PNGS"].split(",")
        render_problems.extend(warp_contrast_problems(run.out, filter(None, package_icons)))
    run.ok = (
        "FOAMY DONE" in run.log
        and "FOAMY FAIL" not in run.log
        and not any(marker in run.log for marker in harness.FAILURE_MARKERS + TRAY_ERRORS)
        and not host_commands
        and not check_problems
        and not render_problems
    )
    result = next(
        (line.split("FOAMY RESULT ", 1)[1] for line in run.log.splitlines() if "FOAMY RESULT" in line), "no result"
    )
    ok = run.ok
    print(f"{'PASS' if ok else 'FAIL'} runtime {host_name} ({theme}): {result}")
    if not ok:
        errors = [line for line in run.log.splitlines() if any(marker in line for marker in TRAY_ERRORS)]
        problems = run.failures() + errors + check_problems + render_problems
        print("\n".join("    " + line for line in (problems or run.log.splitlines()[-40:])))
        for line in host_commands:
            print(f"    host command run: {line}")
        # The log is in run.base; the socket directory holds only dead sockets.
        shutil.rmtree(run.sockets)
        print(f"    log kept at {run.base}")
        return False
    if shots:
        out = Path(shots) / host_name
        out.mkdir(parents=True, exist_ok=True)
        time.sleep(0.2)
        for line in run.log.splitlines():
            if "FOAMY SHOT " in line:
                name = compose(out, line.split("FOAMY SHOT ", 1)[1], theme)
                print(f"    shot {out}/{name}-screen.png")
    if os.environ.get("FOAMY_TRAY_KEEP") == "1":
        print(f"    log kept at {run.base}")
    else:
        run.cleanup()
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--shots")
    parser.add_argument("--theme", default="dark", choices=["dark", "light"])
    parser.add_argument("--plugin", default=str(PLUGIN), help="plugin directory to load (default: this checkout)")
    parser.add_argument(
        "--shell",
        default=str(PLUGIN / "tests/qml/Runtime.qml"),
        help="test QML to run (default tests/qml/Runtime.qml), e.g. a capture script for an older checkout",
    )
    args = parser.parse_args()
    if args.shots:
        # Composing runs after the test; fail before it rather than with a
        # traceback that leaves the run directory behind.
        try:
            import PIL  # noqa: F401
        except ImportError:
            print("runtime.py: --shots needs Pillow (python-pillow)", file=sys.stderr)
            return 2
    if not (KIT / "preview/harness.py").exists():
        print(f"SKIP: foamy-kit harness not found at {KIT} (set FOAMY_KIT)")
        return 0
    sys.path.insert(0, str(KIT / "preview"))
    import harness

    # Delay selected lookups before launching the shipped helper on the private bus.
    with tempfile.TemporaryDirectory(prefix="foamy-tray-fixture-") as fixture:
        staged = Path(fixture) / "plugin"
        shutil.copytree(
            Path(args.plugin).resolve(), staged, ignore=shutil.ignore_patterns(".git", "__pycache__", "out")
        )
        if (staged / "app-menu.py").is_file():
            (staged / "app-menu.py").rename(staged.parent / "real-app-menu.py")
            (staged / "app-menu.py").write_text(
                'import os, sys\nos.execvp("fixture-tray-menu", ["fixture-tray-menu", *sys.argv[1:]])\n'
            )
        results = [
            run_host(harness, host, args.shots, args.theme, staged, args.shell)
            for host in harness.available_hosts(what="tray runtime")
        ]
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())

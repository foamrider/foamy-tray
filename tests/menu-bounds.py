#!/usr/bin/env python3
"""Exercise bounded tray menu pages with normal synthetic entries on an offscreen window."""

import os
from pathlib import Path
import shutil
import sys

PLUGIN = Path(__file__).resolve().parents[1]
KIT = Path(os.environ.get("FOAMY_KIT", Path.home() / "GitHub/Personal/foamy-kit"))
sys.path.insert(0, str(KIT / "preview"))
import harness


def main():
    scene = (PLUGIN / "tests/qml/MenuBounds.qml").read_text()
    for host in harness.available_hosts(what="tray menu pages"):
        for width, theme in [(168, "dark"), (320, "light")]:
            with harness.Run(host, scene, plugin=PLUGIN, theme=theme, bus="none") as run:
                run.env["FOAMY_MENU_WIDTH"] = str(width)
                run.run(timeout=10)
                if not run.ok or run.host_commands():
                    print(run.log)
                    return 1
                if dest := os.environ.get("FOAMY_MENU_SHOTS"):
                    for png in run.out.glob("*.png"):
                        shutil.copyfile(png, Path(dest) / f"{host}-{width}-{png.name}")
                print(f"PASS tray menu pages, Omarchy {host}, {width}px, {theme}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

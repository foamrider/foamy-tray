"""Check discovery when another registered tray application exits during a read."""

from pathlib import Path
import runpy
import unittest
from unittest.mock import Mock

import dbus

HELPER = runpy.run_path(str(Path(__file__).resolve().parents[1] / "onepassword-pixmap.py"))


class DiscoveryTest(unittest.TestCase):
    def test_vanished_registration_keeps_the_live_frame(self):
        names = ["org.freedesktop.StatusNotifierItem-11-1", "org.freedesktop.StatusNotifierItem-12-1"]
        for when in ("owner", "id"):
            with self.subTest(when=when):
                bus = Mock()
                missing = dbus.DBusException(name="org.freedesktop.DBus.Error.NameHasNoOwner")
                gone = dbus.DBusException(name="org.freedesktop.DBus.Error.ServiceUnknown")
                bus.get_name_owner.side_effect = [":1.0", ":1.1", missing if when == "owner" else ":1.2"]
                replies = [dbus.Array(names, signature="s"), HELPER["ITEM_ID"]]
                if when == "id":
                    replies.append(gone)
                bus.call_blocking.side_effect = [*replies, b"frame"]
                self.assertEqual(HELPER["native_frames"](bus), b"frame")
                self.assertEqual(bus.call_blocking.call_args.args[0], ":1.1")


if __name__ == "__main__":
    unittest.main()

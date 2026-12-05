"""Exercise native icon discovery and encoding without a session bus."""

import base64
from pathlib import Path
import runpy
import struct
import unittest
from unittest.mock import Mock
import zlib

import dbus

HELPER = runpy.run_path(str(Path(__file__).resolve().parents[1] / "tray-pixmap.py"))
ITEM = "1Password_status_icon_"
SERVICE = "org.freedesktop.StatusNotifierItem-"


class DiscoveryTest(unittest.TestCase):
    def test_registration_forms_pin_id_and_frame_to_the_same_endpoint(self):
        for entry, service, path in (
            (f"{SERVICE}22-1", f"{SERVICE}22-1", "/StatusNotifierItem"),
            (":1.22/org/discord/Tray", ":1.22", "/org/discord/Tray"),
            ("org.discord.App/Indicator", "org.discord.App", "/Indicator"),
        ):
            with self.subTest(entry=entry):
                bus = Mock()
                bus.get_name_owner.side_effect = [":1.0", *([] if service.startswith(":") else [":1.22"]), ":1.33"]
                bus.call_blocking.side_effect = [
                    dbus.Array([entry, f"{SERVICE}33-2"], signature="s"),
                    "discord_status_icon_1",
                    "another-app",
                    b"discord",
                ]
                self.assertEqual(HELPER["native_frames"](bus, "discord_status_icon_1"), b"discord")
                self.assertEqual(bus.call_blocking.call_args.args[:2], (":1.22", path))

    def test_attention_property_and_normal_fallback(self):
        empty = dbus.Array([], signature="(iiay)")
        absent = dbus.DBusException(name="org.freedesktop.DBus.Error.UnknownProperty")
        for reply, expected in ((b"alert", b"alert"), (empty, b"ordinary"), (absent, b"ordinary")):
            with self.subTest(reply=reply):
                bus = Mock()
                bus.call_blocking.side_effect = [dbus.Array([":1.22/Tray"], signature="s"), "app", reply, b"ordinary"]
                self.assertEqual(HELPER["native_frames"](bus, "app", "attention"), expected)
                keys = [call.args[5][1] for call in bus.call_blocking.call_args_list[2:]]
                self.assertEqual(keys, ["AttentionIconPixmap"] + (["IconPixmap"] if expected == b"ordinary" else []))

    def test_missing_attention_preserves_a_trusted_theme_source(self):
        bus = Mock()
        bus.call_blocking.side_effect = [
            dbus.Array([":1.22/Tray"], signature="s"),
            "app",
            dbus.Array([], signature="(iiay)"),
        ]
        with self.assertRaises(ValueError):
            HELPER["encode"](HELPER["native_frames"](bus, "app", "attention-only"))
        self.assertEqual(bus.call_blocking.call_args.args[5][1], "AttentionIconPixmap")

    def test_ambiguous_and_invalid_ids(self):
        for invalid in ("", "a" * 256, "abc\x00", "2\n"):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                HELPER["native_frames"](Mock(), invalid)
        bus = Mock()
        bus.get_name_owner.side_effect = [":1.0", ":1.11", ":1.12"]
        bus.call_blocking.side_effect = [
            dbus.Array([f"{SERVICE}11-2", f"{SERVICE}12-2"], signature="s"),
            ITEM + "2",
            ITEM + "2",
        ]
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            HELPER["native_frames"](bus, ITEM + "2")

    def test_disappearing_and_unresponsive_peers(self):
        names = [f"{SERVICE}11-2", f"{SERVICE}12-2"]
        for when, error, live in (
            ("owner", "NameHasNoOwner", False),
            ("id", "ServiceUnknown", False),
            ("id", "UnknownObject", True),
            ("id", "UnknownMethod", True),
            ("id", "NoReply", False),
            ("id", "NoReply", True),
        ):
            with self.subTest(when=when, error=error, live=live):
                bus = Mock()
                failure = dbus.DBusException(name="org.freedesktop.DBus.Error." + error)
                bus.get_name_owner.side_effect = [":1.0", failure if when == "owner" else ":1.2", ":1.1"]
                bus.name_has_owner.return_value = live
                replies = [dbus.Array(names, signature="s")]
                if when == "id":
                    replies.append(failure)
                bus.call_blocking.side_effect = [*replies, ITEM + "2", b"frame"]
                if error == "NoReply" and live:
                    with self.assertRaises(dbus.DBusException):
                        HELPER["native_frames"](bus, ITEM + "2")
                else:
                    self.assertEqual(HELPER["native_frames"](bus, ITEM + "2"), b"frame")
                    self.assertEqual(bus.call_blocking.call_args.args[0], ":1.1")
                if error == "NoReply":
                    bus.name_has_owner.assert_called_once_with(":1.2")


class EncodingTest(unittest.TestCase):
    def test_largest_frame_retains_colour_and_alpha(self):
        frames = [(1, 1, bytes(4)), (2, 2, bytes((128, 40, 160, 200)) * 4)]
        png = base64.b64decode(HELPER["encode"](dbus.Array(frames, signature="(iiay)")))
        self.assertEqual(struct.unpack_from(">II", png, 16), (2, 2))
        size = struct.unpack_from(">I", png, 33)[0]
        self.assertEqual(zlib.decompress(png[41 : 41 + size]), (b"\0" + bytes((40, 160, 200, 128)) * 2) * 2)

    def test_invalid_frames(self):
        for frames in ([], [(1, 1, bytes(4))] * 17, [(257, 1, bytes(1028))], [(1, 0, b"")], [(2, 2, bytes(15))]):
            with self.subTest(frames=len(frames)), self.assertRaises(ValueError):
                HELPER["encode"](dbus.Array(frames, signature="(iiay)"))


if __name__ == "__main__":
    unittest.main()

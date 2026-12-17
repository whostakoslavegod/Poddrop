"""Offline tests using synthetic ZIPs and a mock signer. No Keychain access."""
import base64
import importlib.util
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET
import zipfile


script = Path(__file__).resolve().parents[1] / "scripts/update-feeds.py"
spec = importlib.util.spec_from_file_location("update_feeds", script)
feeds = importlib.util.module_from_spec(spec)
spec.loader.exec_module(feeds)
PUBLIC = base64.b64encode(b"p" * 32).decode()
SIGNATURE = base64.b64encode(b"s" * 64).decode()


class FeedTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.dist = self.root / "dist"
        self.output = self.dist / "updates"
        self.dist.mkdir()
        self.info = dict(CFBundleVersion="18", CFBundleShortVersionString="2.2",
                         CFBundleIdentifier="local.poddrop.mac", CFBundleExecutable="Poddrop",
                         LSMinimumSystemVersion="14.0")
        (self.root / "Info.plist").write_bytes(plistlib.dumps(self.info))
        self.archive("Apple-Silicon", 0x0100000C)
        self.archive("Intel", 0x01000007)
        mock = patch.object(feeds, "sparkle", side_effect=self.sign)
        self.signer = mock.start()
        self.addCleanup(mock.stop)

    def archive(self, platform, cpu, **changes):
        info = dict(self.info, SUFeedURL=f"{feeds.BASE}/updates/appcast-{platform}.xml",
                    SUPublicEDKey=PUBLIC, SURequireSignedFeed=True, SURequireFeedBundleIdentifier=True,
                    SUVerifyUpdateBeforeExtraction=True)
        info.update(changes)
        with zipfile.ZipFile(self.dist / f"Poddrop-2.2-{platform}-macOS.zip", "w") as archive:
            archive.writestr("Poddrop.app/Contents/Info.plist", plistlib.dumps(info))
            archive.writestr("Poddrop.app/Contents/MacOS/Poddrop", b"\xcf\xfa\xed\xfe" + cpu.to_bytes(4, "little"))

    @staticmethod
    def sign(tool, *args):
        if tool == "generate_keys":
            return PUBLIC
        if args[0] == "-p":
            return SIGNATURE
        return ""

    def test_feeds(self):
        feeds.generate(self.root)
        ns = {"s": feeds.SPARKLE}
        for platform in ("Apple-Silicon", "Intel"):
            xml = ET.parse(self.output / f"appcast-{platform}.xml")
            self.assertEqual(xml.findtext("channel/s:bundleIdentifier", namespaces=ns), "local.poddrop.mac")
            item = xml.find("channel/item")
            self.assertEqual(item.findtext("s:version", namespaces=ns), "18")
            self.assertEqual(item.findtext("s:shortVersionString", namespaces=ns), "2.2")
            self.assertEqual(item.findtext("s:minimumSystemVersion", namespaces=ns), "14.0")
            self.assertEqual(item.findtext("s:hardwareRequirements", namespaces=ns),
                             "arm64" if platform == "Apple-Silicon" else None)
            archive = self.dist / f"Poddrop-2.2-{platform}-macOS.zip"
            enclosure = item.find("enclosure")
            self.assertEqual(enclosure.get("url"), f"{feeds.BASE}/downloads/{archive.name}")
            self.assertEqual(int(enclosure.get("length")), archive.stat().st_size)
            self.assertEqual(enclosure.get(f"{{{feeds.SPARKLE}}}edSignature"), SIGNATURE)
            self.signer.assert_any_call("sign_update", "--verify", archive, SIGNATURE)

    def test_mismatch_refused_before_signing(self):
        for cpu, fields in [(0x0100000C, {}), (0x01000007, dict(SUPublicEDKey="wrong")),
                            (0x01000007, dict(CFBundleVersion="17")), (0x01000007, dict(SUFeedURL="wrong"))]:
            self.archive("Intel", cpu, **fields)
            with self.assertRaises(ValueError):
                feeds.generate(self.root)
            self.assertFalse(self.output.exists())
        self.assertTrue(all(call.args[0] == "generate_keys" for call in self.signer.call_args_list))

    def test_second_feed_verification_failure_preserves_both(self):
        def verify(tool, *args):
            if args[0] == "--verify" and args[1].name == "appcast-Intel.xml":
                raise ValueError("Invalid XML signature")
            return self.sign(tool, *args)
        self.signer.side_effect = verify
        self.output.mkdir()
        for platform in feeds.CPUS:
            (self.output / f"appcast-{platform}.xml").write_text("old")
        with self.assertRaises(ValueError):
            feeds.generate(self.root)
        self.assertEqual([f.read_text() for f in self.output.iterdir()], ["old", "old"])


if __name__ == "__main__":
    unittest.main()

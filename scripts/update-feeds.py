#!/usr/bin/env python3
"""Sign both Poddrop update archives and create local Sparkle feeds. Does not publish."""
import base64
from datetime import datetime, timezone
from email.utils import format_datetime
from pathlib import Path
import plistlib
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
import zipfile


ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / ".build/sparkle-2.11.0/bin"
ACCOUNT = "local.poddrop.mac.updates"
BASE = "https://raw.githubusercontent.com/whostakoslavegod/Poddrop/main/docs"
BUNDLE = "local.poddrop.mac"
CPUS = {"Apple-Silicon": 0x0100000C, "Intel": 0x01000007}
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)


def sparkle(tool, *args):
    result = subprocess.run([TOOLS / tool, "--account", ACCOUNT, *args],
                            text=True, capture_output=True)
    if result.returncode:
        message = result.stdout + result.stderr
        if "keychain" in message.lower():
            raise ValueError(f"{tool} could not access the Poddrop signing key in Keychain")
        raise ValueError(f"{tool} failed while {'verifying' if '--verify' in args else 'signing'} the update")
    return result.stdout.strip()


def validate_archive(path, platform, expected, public_key):
    prefix = "Poddrop.app/Contents/"
    plist = prefix + "Info.plist"
    executable = prefix + "MacOS/Poddrop"
    with zipfile.ZipFile(path) as archive:
        for name in (plist, executable):
            if archive.namelist().count(name) != 1:
                raise ValueError(f"{path.name} missing or duplicate {name}")
        info = plistlib.loads(archive.read(plist))
        with archive.open(executable) as binary:
            if binary.read(8) != b"\xcf\xfa\xed\xfe" + CPUS[platform].to_bytes(4, "little"):
                raise ValueError(f"{path.name} has the wrong architecture")
    fields = dict(expected, SUPublicEDKey=public_key,
                  SUFeedURL=f"{BASE}/updates/appcast-{platform}.xml",
                  SURequireSignedFeed=True, SURequireFeedBundleIdentifier=True,
                  SUVerifyUpdateBeforeExtraction=True)
    for key, value in fields.items():
        if info.get(key) != value:
            raise ValueError(f"{path.name} mismatched {key}")


def write_feed(feed, archive, platform, info, date, signature):
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = f"Poddrop for Mac ({platform})"
    ET.SubElement(channel, f"{{{SPARKLE}}}bundleIdentifier").text = BUNDLE
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = "Poddrop " + info["CFBundleShortVersionString"]
    ET.SubElement(item, "pubDate").text = date
    for tag, key in [("version", "CFBundleVersion"), ("shortVersionString", "CFBundleShortVersionString"),
                     ("minimumSystemVersion", "LSMinimumSystemVersion")]:
        ET.SubElement(item, f"{{{SPARKLE}}}{tag}").text = info[key]
    if platform == "Apple-Silicon":
        ET.SubElement(item, f"{{{SPARKLE}}}hardwareRequirements").text = "arm64"
    ET.SubElement(item, "enclosure", {
        "url": f"{BASE}/downloads/{archive.name}", "type": "application/octet-stream",
        "length": str(archive.stat().st_size), f"{{{SPARKLE}}}edSignature": signature,
    })
    ET.indent(rss, space="  ")
    ET.ElementTree(rss).write(feed, encoding="utf-8", xml_declaration=True)


def generate(root=ROOT):
    info = plistlib.loads((root / "Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    if (info["CFBundleIdentifier"] != BUNDLE or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", version)
            or not re.fullmatch(r"[1-9][0-9]*", info["CFBundleVersion"])):
        raise ValueError("Invalid Poddrop release metadata")
    expected = {key: info[key] for key in ("CFBundleIdentifier", "CFBundleShortVersionString",
                                         "CFBundleVersion", "LSMinimumSystemVersion", "CFBundleExecutable")}
    public_key = sparkle("generate_keys", "-p")
    if len(base64.b64decode(public_key, validate=True)) != 32:
        raise ValueError("Missing or invalid Sparkle public key")
    dist = root / "dist"
    output = dist / "updates"
    archives = {}
    for platform in CPUS:
        archive = dist / f"Poddrop-{version}-{platform}-macOS.zip"
        validate_archive(archive, platform, expected, public_key)
        archives[platform] = archive

    # Keep both old feeds until the new archives and signed XML have all verified.
    date = format_datetime(datetime.now(timezone.utc))
    with TemporaryDirectory(dir=dist) as stage:
        feeds = []
        for platform, archive in archives.items():
            signature = sparkle("sign_update", "-p", archive)
            if len(base64.b64decode(signature, validate=True)) != 64:
                raise ValueError("Invalid Sparkle archive signature")
            sparkle("sign_update", "--verify", archive, signature)
            feed = Path(stage) / f"appcast-{platform}.xml"
            write_feed(feed, archive, platform, info, date, signature)
            sparkle("sign_update", feed)
            sparkle("sign_update", "--verify", feed)
            feeds.append(feed)
        output.mkdir(exist_ok=True)
        for feed in feeds:
            feed.replace(output / feed.name)
    return output


if __name__ == "__main__":
    try:
        print(f"Signed and verified both Poddrop feeds in {generate()}")
    except (OSError, KeyError, ValueError, zipfile.BadZipFile, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as error:
        sys.exit(f"Failed to generate updates: {error}")

#!/usr/bin/env python3
"""Install and relaunch an isolated macOS fixture via a signed loopback Sparkle feed."""
import http.server
import plistlib
from pathlib import Path
import subprocess
import tempfile
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
KIT = ROOT / ".build/sparkle-2.11.0"


def run(*cmd):
    return subprocess.check_output(cmd, text=True).strip()


def test(root, server):
    bundle_id = "local.poddrop.updatefixture." + uuid.uuid4().hex
    address = f"http://127.0.0.1:{server.server_port}"
    app = root / "UpdaterSmoke.app"
    contents = app / "Contents"
    binary = contents / "MacOS/UpdaterSmoke"
    binary.parent.mkdir(parents=True)
    # A clean classic.sh build keeps sign_update in KIT and the framework in the app.
    framework = KIT / "Sparkle.framework"
    if not framework.exists():
        version = plistlib.loads((ROOT / "Info.plist").read_bytes())["CFBundleShortVersionString"]
        framework = next((ROOT / "dist").glob(f"{version}-*/Poddrop.app/Contents/Frameworks/Sparkle.framework"), None)
    if not framework or not (KIT / "bin/sign_update").exists():
        raise SystemExit("Build Poddrop with zsh scripts/classic.sh first.")
    run("ditto", framework, contents / "Frameworks/Sparkle.framework")
    run("xcrun", "clang", "-fobjc-arc", "-F", framework.parent, "-framework", "AppKit", "-framework", "Sparkle",
        "-Wl,-rpath,@executable_path/../Frameworks", ROOT / "Tests/UpdaterSmoke.m", "-o", binary)
    # One disposable signing key. Only the public key goes into the fixture.
    seed = root / "seed"
    public = run("xcrun", "swift", "-e", """
        import Foundation
        import CryptoKit
        let pair = Curve25519.Signing.PrivateKey()
        try pair.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments.last!))
        print(pair.publicKey.rawRepresentation.base64EncodedString())
        """, seed)
    signer = (KIT / "bin/sign_update", "--ed-key-file", seed)
    info = contents / "Info.plist"
    archive = root / "fixture.zip"
    for build in ("2", "1"):
        info.write_bytes(plistlib.dumps(dict(
            CFBundleIdentifier=bundle_id, CFBundleExecutable=binary.name, CFBundleName=binary.name,
            CFBundleVersion=build, CFBundleShortVersionString=build + ".0", CFBundlePackageType="APPL",
            LSUIElement=True, NSAppTransportSecurity=dict(NSAllowsLocalNetworking=True),
            SUPublicEDKey=public, SUFeedURL=address + "/appcast.xml", SURequireSignedFeed=True,
            SURequireFeedBundleIdentifier=True, SUVerifyUpdateBeforeExtraction=True,
            SUEnableAutomaticChecks=False, SUAllowsPackageUpdates=False)))
        run("codesign", "--force", "--sign", "-", app)
        if build == "2":
            run("ditto", "-c", "-k", "--keepParent", app, archive)
    signature = run(*signer, "-p", archive)
    feed = root / "appcast.xml"
    feed.write_text(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><title>Fixture</title><sparkle:bundleIdentifier>{bundle_id}</sparkle:bundleIdentifier>
<item><title>Fixture 2</title><sparkle:version>2</sparkle:version>
<sparkle:shortVersionString>2.0</sparkle:shortVersionString>
<enclosure url="{address}/fixture.zip" sparkle:edSignature="{signature}"
length="{archive.stat().st_size}" type="application/octet-stream"/></item></channel></rss>
""")
    run(*signer, feed)
    seed.unlink()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    result = root / "result"
    process = subprocess.Popen([binary])
    try:
        deadline = time.monotonic() + 40
        while not result.exists() and time.monotonic() < deadline:
            time.sleep(0.2)
        status = result.read_text() if result.exists() else "Timed out waiting for replacement and relaunch"
        if status != "restarted" or plistlib.loads(info.read_bytes())["CFBundleVersion"] != "2":
            raise RuntimeError(status)
        run("codesign", "--verify", "--deep", "--strict", app)
        print("PASS Sparkle signed loopback update, replacement 1 → 2 and relaunch")
    finally:
        if process.poll() is None:
            process.terminate()
        process.wait(timeout=5)
        server.shutdown()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="UpdaterSmoke-") as directory:
        class FixtureServer(http.server.SimpleHTTPRequestHandler):
            def __init__(self, *args):
                super().__init__(*args, directory=directory)

            def send_head(self):
                if self.path not in ("/appcast.xml", "/fixture.zip"):
                    self.send_error(404)
                    return None
                return super().send_head()

        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), FixtureServer) as server:
            test(Path(directory), server)

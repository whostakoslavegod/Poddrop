"""Validate deployment metadata and linked libraries of a Poddrop Legacy build."""
import plistlib
import re
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1]) / "Contents"
info = plistlib.loads((root / "Info.plist").read_bytes())
if info["LSMinimumSystemVersion"] != "10.14" or info["CFBundleIdentifier"] != "local.poddrop.legacy":
    sys.exit("Unexpected app metadata")
runtime = root / "Frameworks"
binaries = [root / "MacOS" / name for name in ("PoddropLegacy", "lame", "PoddropTouch")]

def apple(tool, *args):
    return subprocess.check_output(["xcrun", tool, *args], text=True)

for file in binaries + sorted(runtime.glob("*.dylib")):
    if apple("lipo", "-archs", file).strip() != "x86_64":
        sys.exit(f"Wrong architecture in {file}")
    commands = apple("otool", "-l", file)
    version = re.search(r"cmd LC_(?:BUILD_VERSION|VERSION_MIN_MACOSX).*?\n\s+(?:minos|version) (\d+[.\d]+)", commands, re.S)
    if not version or tuple(map(int,version[1].split("."))) > (10,14,0):
        sys.exit(f"Incorrect minimum OS for {file}")
    if file not in binaries:
        continue
    for line in apple("otool","-L",file).splitlines()[1:]:
        dep = line.split(" (")[0].strip()
        if not dep.startswith(("/usr/lib/", "/System/Library/", "@rpath/libswift")):
            sys.exit(f"Nonportable dependency {dep}")
        if "weak)" in line:
            continue
        if any(f in dep for f in ("SwiftUI", "Combine.framework", "CryptoKit", "UniformTypeIdentifiers", "libswift_Concurrency")):
            sys.exit(f"Newer library required by {file} · {dep}")
        if dep.startswith("@rpath/") and not (runtime / Path(dep).name).is_file():
            sys.exit(f"Missing Swift library {dep}")
    if file == binaries[0] and "@executable_path/../Frameworks" not in commands:
        sys.exit("Missing Swift runtime path")
    print(f"PASS {file.name} · x86_64 · macOS {version[1]}")
if not (runtime / "libswiftCore.dylib").is_file():
    sys.exit("Swift runtime missing for early Mojave")
print("PASS bundled Swift libraries ·",len(list(runtime.glob("*.dylib"))))

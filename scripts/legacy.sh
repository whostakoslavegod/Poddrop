#!/bin/zsh
# Isolated Intel build. Run with Swift 6.1 and the macOS 15.5 SDK.
set -euo pipefail
cd "${0:A:h:h}"
action=${1:-build}
case $action in
    build|test|typecheck|kit) ;;
    *) echo "Usage: zsh scripts/legacy.sh [build|test|typecheck|kit]" >&2; exit 2 ;;
esac
out="$PWD/.build/legacy"
mkdir -p "$out" dist
target=x86_64-apple-macosx10.14
compiler=(xcrun swiftc -swift-version 5 -parse-as-library -target "$target"
    -D PODDROP_LEGACY -module-cache-path "$out/modules" -file-prefix-map "$PWD=Poddrop")
kit=(Vendor/MinpodKit/**/*.swift)
key=$( (xcrun swiftc --version; shasum -a 256 "${kit[@]}" "$0") | shasum -a 256)
if [[ ! -f "$out/libMinpodKit.a" || ! -f "$out/MinpodKit.swiftmodule" || ! -f "$out/kit.sha" || $(cat "$out/kit.sha") != "$key" ]]; then
    "${compiler[@]}" -O -whole-module-optimization -emit-library -static -emit-module -module-name MinpodKit "${kit[@]}" \
        -o "$out/libMinpodKit.a" -emit-module-path "$out/MinpodKit.swiftmodule"
    print -r -- "$key" > "$out/kit.sha"
fi
if [[ $action == kit ]]; then exit 0; fi
PODDROP_LEGACY=1 zsh scripts/lame.sh x86_64
python3 scripts/legacy-audio.py --"$action"
compiler+=(-I "$out" -L "$out" -lMinpodKit)
source scripts/devices.sh
core=("${catalog_sources[@]}" Sources/{AlbumGrouping,ArtworkAudit,CoverMatching,Browser,LastFMCredentials}.swift
      "$out"/audio/{CoverSearch,FLACOptions,Import,Repair,LastFMAPI,Scrobbling}.swift
      Legacy/*.swift Tests/Fixture.swift)
if [[ $action == test ]]; then
    "${compiler[@]}" -whole-module-optimization "${core[@]}" Tests/{PlayerLooks,GroupingTests,OptionsTests,RemovalTests,LegacyFMTests,ShuffleTests,ShuffleStatsTests,OnTheGoTests,LegacyTests}.swift "$out"/audio/{OldCatalogTests,NanoSQLiteTests,DeviceWriteTests}.swift -o "$out/LegacyTests"
    "$out/LegacyTests" -appLanguage ru
    for suite in Tests/ListeningTests.swift "$out"/audio/{LastFMAPITests,ScrobblingTests}.swift; do
        "${compiler[@]}" -whole-module-optimization "${core[@]}" "$suite" -o "$out/${suite:t:r}"
        "$out/${suite:t:r}" -appLanguage en
        "$out/${suite:t:r}" -appLanguage ru
    done
    exit 0
fi
appSources=(Sources/{TouchUSB,TouchMedia,TouchCovers}.swift Legacy/UI/*.swift)
if [[ $action == typecheck ]]; then
    "${compiler[@]}" -whole-module-optimization -typecheck "${core[@]}" "${appSources[@]}"
    exit 0
fi
stage=$(mktemp -d "$out/package.XXXXXXXX")
release="Poddrop-Legacy-2.2-preview3-Intel"
folder="$stage/Poddrop Legacy"
app="$folder/Poddrop Legacy.app"
mac="$app/Contents/MacOS"
resources="$app/Contents/Resources"
frameworks="$app/Contents/Frameworks"
mkdir -p "$mac" "$resources/LAME" "$frameworks"
"${compiler[@]}" -O -whole-module-optimization "${core[@]}" "${appSources[@]}" \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o "$mac/PoddropLegacy"
xcrun clang -Os -Wall -Wextra -Werror -D PODDROP_LEGACY -target "$target" scripts/TouchReader.c -framework CoreFoundation -o "$mac/PoddropTouch"
cp "$out/lame" "$mac/"
for binary in "$mac/lame" "$mac/PoddropTouch"; do
    codesign --force --sign - --identifier "local.poddrop.legacy.${binary:t}" "$binary"
done
tool=$(xcrun --find swift-stdlib-tool)
runtime="${tool:h:h}/lib/swift-5.0/macosx"
[[ -d "$runtime" ]] || { echo "Missing Swift 5 compatibility runtime in $runtime" >&2; exit 1; }
# Sign the copies individually. The tool's parallel signing can leave only
# .original backups for a subset of the required Swift 5 libraries.
"$tool" --copy --source-libraries "$runtime" --platform macosx --scan-executable "$mac/PoddropLegacy" --destination "$frameworks"
for library in "$frameworks"/*.dylib; do
    codesign --force --sign - "$library"
done
cp -R Resources/{en,ru}.lproj "$resources/"
cp Legacy/TestTone.flac docs/assets/{sleeve-0,sleeve-1}.png "$resources/"
cp Vendor/Minpod-LICENSE "$resources/Minpod-LICENSE.txt"
bundle_device_notices "$resources"
cp Vendor/LAME/{COPYING,LICENSE,README.md,lame-3.100.tar.gz} "$resources/LAME/"
cp scripts/lame.sh "$resources/LAME/"
cp Legacy/Info.plist "$app/Contents/"
cp Legacy/Testing.txt "$folder/Read Me.txt"
if [[ ! -s "$out/AppIcon.icns" || scripts/Icon.swift -nt "$out/AppIcon.icns" || Sources/PlayerArt.swift -nt "$out/AppIcon.icns" ]]; then
    xcrun swiftc -parse-as-library -swift-version 5 -module-cache-path "$out/icon-modules" Sources/PlayerArt.swift scripts/Icon.swift -o "$out/MakeIcon"
    "$out/MakeIcon" "$stage/Poddrop.iconset" "$out/AppIcon.icns"
fi
cp "$out/AppIcon.icns" "$resources/"
plutil -lint "$app/Contents/Info.plist"
# Only the service address belongs in a distribution. A normal source build
# uses the developer's own Last.fm application, configured in the app.
if [[ -n ${PODDROP_LASTFM_CONFIGURATION:-} ]]; then
    print -u2 "Bundling Last.fm credentials is disabled. Use PODDROP_SCROBBLING_ENDPOINT or configure your own credentials in Poddrop."
    exit 1
fi
if [[ -n ${PODDROP_SCROBBLING_ENDPOINT:-} ]]; then
    python3 -B - "$resources/PoddropScrobbling.plist" <<'PYCONFIG'
from pathlib import Path
import os, plistlib, re, sys
endpoint = os.environ["PODDROP_SCROBBLING_ENDPOINT"]
label = r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
match = re.fullmatch(r"https://(" + label + r"(?:\." + label + r")+)/v1/lastfm", endpoint)
if not match or len(match[1]) > 253:
    sys.exit("Expected https://your-service.example/v1/lastfm")
Path(sys.argv[1]).write_bytes(plistlib.dumps({"endpoint": endpoint}))
PYCONFIG
fi
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
python3 scripts/legacy-verify.py "$app"
ditto -c -k --norsrc --keepParent "$folder" "$stage/$release.zip"
mkdir -p "$stage/unpacked"
ditto -x -k "$stage/$release.zip" "$stage/unpacked"
codesign --verify --deep --strict "$stage/unpacked/Poddrop Legacy/Poddrop Legacy.app"
diff -qr "$folder" "$stage/unpacked/Poddrop Legacy"
# Preserve previous local previews, never touch the two stable builds.
if [[ -e "dist/$release" ]]; then mv "dist/$release" "$stage/previous"; fi
mv "$folder" "dist/$release"
mv -f "$stage/$release.zip" dist/
(cd dist && shasum -a 256 "$release.zip" > "$release.zip.sha256")
print -r -- "$PWD/dist/$release.zip"

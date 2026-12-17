#!/bin/zsh
set -eu
if (( $# > 1 )) || [[ ${1:-preview} != preview && ${1:-} != scrobbling && ${1:-} != devices ]]; then
    print -u2 "Usage: zsh scripts/classic.sh [preview|scrobbling|devices]"
    exit 2
fi

source "${0:A:h}/core.sh"
source scripts/devices.sh
sources=("${catalog_sources[@]}" Sources/{FLACOptions,Import,AlbumGrouping,ArtworkAudit,CoverMatching,CoverSearch,Repair,Browser,PlayerArt,DeviceArt,PodThumbnails,LibraryIcons,Model,AlbumReviewView,ToolsUI,Views,GlassControls,Updates}.swift Tests/Fixture.swift)

sources+=(Sources/{TouchUSB,TouchMedia,TouchCovers}.swift)
sources+=(Sources/{Scrobbling,LastFMAPI,LastFMCredentials,LastFM,LastFMPanel}.swift)
if [[ ${1:-} == devices ]]; then
    build_mp3_encoder "$out/lame"
    tests=(Tests/{OldCatalogTests,NanoSQLiteTests,ShuffleTests,ShuffleStatsTests,OnTheGoTests,DeviceWriteTests,DeviceTests}.swift)
    "${compiler[@]}" -whole-module-optimization "${catalog_sources[@]}" Sources/{FLACOptions,Import,AlbumGrouping,ArtworkAudit,CoverMatching,CoverSearch,Repair}.swift Tests/Fixture.swift "${tests[@]}" -o "$out/DeviceTests"
    "$out/DeviceTests" -appLanguage en
    exit 0
fi
if [[ ${1:-} == scrobbling ]]; then
    historyFiles=("${catalog_sources[@]}")
    for suite in ListeningTests LastFMAPITests ScrobblingTests LastFMFlowTests; do
        case "$suite" in
            ListeningTests) files=("${historyFiles[@]}" Tests/Fixture.swift) ;;
            LastFMAPITests) files=(Sources/{Language,LastFMAPI}.swift) ;;
            ScrobblingTests) files=("${historyFiles[@]}" Sources/{LastFMAPI,Scrobbling}.swift) ;;
            LastFMFlowTests) files=("${sources[@]}") ;;
        esac
        "${compiler[@]}" -whole-module-optimization "${files[@]}" "Tests/$suite.swift" -o "$out/$suite"
        "$out/$suite" -appLanguage en
        "$out/$suite" -appLanguage ru
    done
    exit 0
fi
if [[ ${1:-} == preview ]]; then
    build_touch_reader ".build/PoddropTouch"
    build_mp3_encoder ".build/lame"
    for suite in Preview NavigationTests; do
        extra=()
        if [[ $suite == NavigationTests ]]; then
            extra=(Tests/{ArtistRows,PlayerLooks,PodThumbnailsTests,SampleAlbums,TouchCatalogTests}.swift)
        fi
        "${compiler[@]}" -whole-module-optimization "${sources[@]}" "${extra[@]}" "Tests/$suite.swift" -o ".build/Classic$suite"
    done
    exit 0
fi

source "${0:A:h}/sparkle.sh"
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
release="$version-$platform"
stage=$(mktemp -d "$PWD/.build/Classic.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
prepare_sparkle "$stage"
compiler+=(-D PODDROP_SPARKLE -F "$sparkle_dir" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
sources+=(Sources/Installer.swift)
app="$stage/Poddrop.app"
binary="$app/Contents/MacOS/Poddrop"
resources="$app/Contents/Resources"
plist="$app/Contents/Info.plist"
archive="$stage/Poddrop-$release-macOS.zip"
mkdir -p "$app/Contents/MacOS" "$resources"
build_touch_reader "$app/Contents/MacOS/PoddropTouch"
bundle_audio "$app/Contents"
"${compiler[@]}" -O -whole-module-optimization "${sources[@]}" Sources/Poddrop.swift -o "$binary"
xcrun swiftc -parse-as-library -swift-version 5 -module-cache-path "$PWD/.build/icon-modules" Sources/PlayerArt.swift scripts/Icon.swift -o "$stage/MakeIcon"
"$stage/MakeIcon" "$stage/Poddrop.iconset" "$resources/AppIcon.icns"
cp Vendor/Minpod-LICENSE "$resources/Minpod-LICENSE.txt"
cp Info.plist "$plist"
bundle_sparkle "$app/Contents" "$platform"
plutil -lint "$plist"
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

for executable in "$binary" "$app/Contents/MacOS/PoddropTouch" "$app/Contents/MacOS/lame"; do
    [[ $(xcrun lipo -archs "$executable") == "$cpu" ]] || exit 1
done

# Check member names and uncompressed bytes, including resources and the signed executable.
ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"
zipinfo -1 "$archive" > "$stage/members"
unzip -p "$archive" > "$stage/contents"
blocked='/(Helpers|Users|private/var/folders)/'
if LC_ALL=C grep -ailE "$blocked" "$binary" "$stage/members" "$stage/contents"; then
    print -u2 "Unexpected helper or local path in the Classic release."
    exit 1
elif (( $? != 1 )); then
    print -u2 "Could not verify the Classic release."
    exit 1
fi

# Replace the bundle as a unit so no helper from a previous build can survive.
destination="$PWD/dist/$release/Poddrop.app"
zipfile="$PWD/dist/${archive:t}"
mkdir -p "$PWD/dist/$release"
if [[ -e "$destination" ]]; then mv "$destination" "$stage/previous.app"; fi
if ! mv "$app" "$destination" || ! mv -f "$archive" "$zipfile"; then
    if [[ -e "$destination" ]]; then mv "$destination" "$stage/failed.app"; fi
    if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination"; fi
    exit 1
fi
print -r -- "$destination" "$zipfile"

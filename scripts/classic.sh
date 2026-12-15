#!/bin/zsh
set -eu
if (( $# > 1 )) || [[ ${1:-preview} != preview ]]; then
    print -u2 "Usage: zsh scripts/classic.sh [preview]"
    exit 2
fi

source "${0:A:h}/core.sh"
sources=(Sources/{Language,FLACOptions,Import,PlayCounts,Library,AlbumGrouping,CoverOrder,CoverLayout,LayoutTransaction,ArtworkTransaction,ArtworkAudit,CoverMatching,CoverSearch,Repair,Browser,PlayerArt,PlayerUSB,PlayerIdentity,DeviceArt,PodThumbnails,LibraryIcons,Model,AlbumReviewView,ToolsUI,Views,GlassControls}.swift Tests/Fixture.swift)

sources+=(Sources/{TouchUSB,TouchMedia,TouchCatalog,TouchCovers}.swift)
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

version=2.0
release="$version-$platform"
stage=$(mktemp -d "$PWD/.build/Classic.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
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
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string 13 "$plist"
plutil -lint "$plist"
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

#!/bin/zsh
set -eu
cd "${0:A:h:h}"
cpu=${PODDROP_ARCH:-$(uname -m)}
case "$cpu" in
    arm64) platform=Apple-Silicon ;;
    x86_64) platform=Intel ;;
    *) print -u2 "Unknown target $cpu"; exit 2 ;;
esac
out="$PWD/.build/$cpu"
mkdir -p "$out"
target="$cpu-apple-macosx14.0"
compiler=(xcrun swiftc -swift-version 5 -parse-as-library -target "$target" -module-cache-path "$out/modules" -file-prefix-map "$PWD=Poddrop")
kit=(Vendor/MinpodKit/**/*.swift)
kit_hash=$(shasum -a 256 "${kit[@]}" scripts/core.sh | shasum -a 256)
if [[ ! -e $out/libMinpodKit.a || ! -e $out/MinpodKit.swiftmodule || ! -e $out/kit.sha || "$(cat "$out/kit.sha")" != "$kit_hash" ]]; then
    "${compiler[@]}" -O -whole-module-optimization -emit-library -static -emit-module -module-name MinpodKit "${kit[@]}" -o "$out/libMinpodKit.a" -emit-module-path "$out/MinpodKit.swiftmodule"
    print -r -- "$kit_hash" > "$out/kit.sha"
fi
compiler+=(-I "$out" -L "$out" -lMinpodKit)

build_touch_reader() {
    local destination="$1"
    xcrun clang -Os -Wall -Wextra -Werror -target "$cpu-apple-macosx14.0" scripts/TouchReader.c -framework CoreFoundation -o "$destination"
    codesign --force --sign - --identifier local.poddrop.mac.touch "$destination"
}

build_mp3_encoder() {
    local destination="$1"
    zsh scripts/lame.sh "$cpu"
    cp ".build/lame-$cpu/lame" "$destination"
    codesign --force --sign - --identifier local.poddrop.mac.lame "$destination"
}

bundle_audio() {
    local contents="$1"
    build_mp3_encoder "$contents/MacOS/lame"
    bundle_device_notices "$contents/Resources"
    mkdir -p "$contents/Resources/LAME"
    cp Vendor/LAME/{COPYING,LICENSE,README.md} "$contents/Resources/LAME/"
    cp -R Resources/{en,ru}.lproj "$contents/Resources/"
}

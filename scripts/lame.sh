#!/bin/zsh
# Build the original LAME frontend and its static encoder library offline.
set -euo pipefail
cd "${0:A:h:h}"
if (( $# != 1 )) || [[ $1 != arm64 && $1 != x86_64 ]]; then
    print -u2 "Usage: zsh scripts/lame.sh arm64|x86_64"
    exit 2
fi
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CPATH C_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH CFLAGS CPPFLAGS LDFLAGS LIBS
cpu=$1
source_archive=Vendor/LAME/lame-3.100.tar.gz
expected=ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e
print -r -- "$expected  $source_archive" | shasum -a 256 -c - >/dev/null
out="$PWD/.build/lame-$cpu"
mkdir -p "$out"

valid_binary() {
    [[ -x $1 && $(xcrun lipo -archs "$1") == "$cpu" ]] || return 1
    xcrun otool -L "$1" | awk 'NR > 1 && $1 !~ /^\/(usr\/lib|System\/Library)\// {exit 1}'
}

if [[ "$out/lame" -nt scripts/lame.sh && "$out/lame" -nt "$source_archive" ]] && valid_binary "$out/lame"; then
    exit 0
fi
stage=$(mktemp -d "$out/build.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
tar -xzf "$source_archive" -C "$stage"
build_cpu=$(uname -m)
(
    cd "$stage/lame-3.100"
    export MACOSX_DEPLOYMENT_TARGET=14.0
    export CC=/usr/bin/clang
    export CFLAGS="-target $cpu-apple-macosx14.0 -O2 -std=gnu11"
    export LDFLAGS="-target $cpu-apple-macosx14.0"
    ./configure --build="${build_cpu/arm64/aarch64}-apple-darwin23" \
        --host="${cpu/arm64/aarch64}-apple-darwin23" \
        --disable-decoder --disable-shared --enable-static --disable-dynamic-frontends \
        --disable-dependency-tracking --disable-debug --disable-nasm --disable-gtktest \
        --disable-rpath --without-libiconv-prefix --with-fileio=lame
    make -j4 -C libmp3lame
    make -j4 -C frontend lame
) > "$out/build.log" 2>&1 || { tail -50 "$out/build.log" >&2; exit 1; }
cli="$stage/lame-3.100/frontend/lame"
if ! valid_binary "$cli"; then
    print -u2 "LAME architecture or dynamic dependencies are not portable."
    exit 1
fi
mv -f "$cli" "$out/lame"

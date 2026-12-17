#!/bin/zsh
# Both app targets and the offline suites build the same catalog handlers.
# Only the deployment target and the per-architecture cache directory differ.
catalog_sources=(Sources/{Language,PlayCounts,Library,CoverOrder,CoverLayout,LayoutTransaction,ArtworkTransaction,PlayerUSB,PlayerIdentity,TouchCatalog,Listening}.swift
                 Sources/Devices/*.swift)
hashkit=(Vendor/HashAB/*.[ch])
hashkey=$( (print -r -- "$target"; shasum -a 256 "${hashkit[@]}" scripts/devices.sh) | shasum -a 256)
if [[ ! -s "$out/libPodHashAB.a" || ! -f "$out/hashab.sha" || $(cat "$out/hashab.sha") != "$hashkey" ]]; then
    objects=()
    for file in Vendor/HashAB/*.c; do
        xcrun clang -Os -fno-strict-aliasing -target "$target" -c "$file" -o "$out/${file:t:r}.o"
        objects+=("$out/${file:t:r}.o")
    done
    xcrun libtool -static -o "$out/libPodHashAB.a" "${objects[@]}"
    print -r -- "$hashkey" > "$out/hashab.sha"
fi
compiler+=(-I Vendor/HashAB -lPodHashAB)

bundle_device_notices() {
    cp Vendor/HashAB/NOTICE "$1/HashAB-Notice.txt"
    cp Vendor/HashAB/LICENSE "$1/HashAB-License.txt"
}

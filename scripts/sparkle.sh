#!/bin/zsh
# Sourced by classic.sh. Verify the pinned official release before extracting it.
sparkle_version=2.11.0
sparkle_digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e

prepare_sparkle() {
    local stage_dir="$1" package="Sparkle-$sparkle_version.tar.xz"
    local archive="$PWD/.build/$package"
    if [[ ! -f "$archive" ]]; then
        curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
            --retry 2 --max-time 120 "https://github.com/sparkle-project/Sparkle/releases/download/$sparkle_version/$package" \
            -o "$stage_dir/$package"
        (cd "$stage_dir" && print -r -- "$sparkle_digest  $package" | shasum -a 256 -c -)
        mv "$stage_dir/$package" "$archive"
    fi
    (cd .build && print -r -- "$sparkle_digest  $package" | shasum -a 256 -c -)
    sparkle_dir="$stage_dir/SparkleKit"
    mkdir -p "$sparkle_dir"
    tar -xJf "$archive" -C "$sparkle_dir" ./Sparkle.framework ./LICENSE ./bin
    codesign --verify --deep --strict "$sparkle_dir/Sparkle.framework"
    # Release signing is a separate, optional maintainer step.
    mkdir -p ".build/sparkle-$sparkle_version/bin"
    for tool in generate_keys sign_update; do
        cp "$sparkle_dir/bin/$tool" "$stage_dir/$tool"
        mv -f "$stage_dir/$tool" ".build/sparkle-$sparkle_version/bin/$tool"
    done
}

bundle_sparkle() {
    local contents="$1" platform_name="$2"
    local feed="https://raw.githubusercontent.com/whostakoslavegod/Poddrop/main/docs/updates/appcast-$platform_name.xml"
    plutil -insert SUFeedURL -string "$feed" "$contents/Info.plist"
    mkdir -p "$contents/Frameworks"
    ditto "$sparkle_dir/Sparkle.framework" "$contents/Frameworks/Sparkle.framework"
    cp "$sparkle_dir/LICENSE" "$contents/Resources/Sparkle-LICENSE.txt"
}

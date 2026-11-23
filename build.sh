#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd)"
if ! sdk_version="$(xcrun --sdk macosx --show-sdk-version)" || [ "${sdk_version%%.*}" -lt 26 ]; then
    printf '%s\n' 'Building 框影 GIF requires Xcode with the macOS 26 SDK or newer.' >&2
    exit 1
fi
output="${1:-$project/.build}"
mkdir -p "$output" "$project/.build/module-cache"
output="$(cd "$output" && pwd)"
build="$(mktemp -d "$output/.kuangying-build.XXXXXXXX")"
bundle="$build/框影 GIF.app"
destination="$output/框影 GIF.app"
previous="$build/previous.app"
lock="$output/.kuangying-publish.lock"
locked=0
published=0

cleanup() {
    local status=$? keep_build=0
    if (( locked && !published )); then
        if [[ ! -d "$bundle" && ( -e "$destination" || -L "$destination" ) ]]; then
            mv "$destination" "$bundle" || keep_build=1
        fi
        if [[ -e "$previous" || -L "$previous" ]]; then
            if [[ -e "$destination" || -L "$destination" ]] || ! mv "$previous" "$destination"; then
                keep_build=1
            fi
        fi
    fi
    if (( keep_build )); then
        printf 'Could not restore the previous application. Build files are in %s\n' "$build" >&2
    else
        rm -rf "$build"
    fi
    if (( locked )); then rmdir "$lock"; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"

archive="$project/ThirdParty/gifsicle-1.98.tar.gz"
printf '%s  %s\n' e9d4cc0816db95c64d32e79f778836db0f1f7eb15868490bd330104e5146b66e "$archive" | shasum -a 256 -c -
tar -xzf "$archive" -C "$build"
gifsicle="$build/gifsicle-1.98"
(
    cd "$gifsicle"
    export MACOSX_DEPLOYMENT_TARGET=15.0
    ./configure --disable-gifview
    make -j4
) >"$build/gifsicle-build.log" 2>&1 || { tail -40 "$build/gifsicle-build.log" >&2; exit 1; }
mkdir -p "$bundle/Contents/Resources/Gifsicle"
cp "$gifsicle/src/gifsicle" "$bundle/Contents/MacOS/gifsicle"
cp "$archive" "$gifsicle/COPYING" "$gifsicle/README.md" "$bundle/Contents/Resources/Gifsicle"
codesign --force --sign - "$bundle/Contents/MacOS/gifsicle"

arch="$(uname -m)"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -O \
    -target "${arch}-apple-macosx15.0" \
    -module-cache-path "$project/.build/module-cache" \
    "$project"/Sources/*.swift -o "$bundle/Contents/MacOS/KuangYingGIF"
cp "$project/Assets/Info.plist" "$bundle/Contents/Info.plist"
cp "$project/Assets/AppIcon.icns" "$bundle/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
if ! mkdir "$lock"; then
    printf 'Cannot publish into %s. Another build may be publishing there.\n' "$output" >&2
    exit 1
fi
locked=1
if [[ -e "$destination" || -L "$destination" ]]; then mv "$destination" "$previous"; fi
mv "$bundle" "$destination"
codesign --verify --deep --strict "$destination"
published=1
printf '%s\n' "$destination"

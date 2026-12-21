#!/usr/bin/env bash
# Build FastChat's core for the iPhone: everything but the windows, as one static
# library per SDK that the Xcode project links.
#
#   ios/build-core.sh                  (the simulator and the device)
#   ios/build-core.sh iphonesimulator  (one of them)
#   ios/build-core.sh iphoneos
#
# Needs CMake 3.24+ and the Xcode command line tools. The libraries come out in
# ios/build/lib/<sdk>/libFastChatCore.a: FastChat's core and the libraries it is
# built with (SQLite, miniz), in one.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
config="${CONFIGURATION:-Release}"
ios_min="${IPHONEOS_DEPLOYMENT_TARGET:-17.0}"
sdks=("${@:-iphonesimulator iphoneos}")
# shellcheck disable=SC2206
sdks=(${sdks[*]})

# Xcode runs this with its own environment; CMake comes from Homebrew.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

for sdk in "${sdks[@]}"; do
    case "$sdk" in
        iphoneos) archs="arm64" ;;
        iphonesimulator) archs="arm64;x86_64" ;;
        *) echo "usage: $0 [iphonesimulator] [iphoneos]" >&2; exit 2 ;;
    esac
    build="$root/ios/build/core-$sdk"
    cmake -S "$root" -B "$build" -G Ninja \
        -DCMAKE_SYSTEM_NAME=iOS \
        -DCMAKE_OSX_SYSROOT="$sdk" \
        -DCMAKE_OSX_ARCHITECTURES="$archs" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET="$ios_min" \
        -DCMAKE_BUILD_TYPE="$config" \
        -DFETCHCONTENT_QUIET=ON >/dev/null
    cmake --build "$build" --target fastchat_core

    # One library of them all, for the app to link
    out="$root/ios/build/lib/$sdk"
    mkdir -p "$out"
    libs=()
    while IFS= read -r lib; do libs+=("$lib"); done < <(find "$build" -name '*.a' -not -path '*/CMakeFiles/*')
    libtool -static -no_warning_for_no_symbols -o "$out/libFastChatCore.a" "${libs[@]}"
    echo "FastChatCore for $sdk: $out/libFastChatCore.a"
done

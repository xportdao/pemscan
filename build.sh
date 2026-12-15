#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
if [[ ! -d "$sdk" ]]; then sdk=$(xcrun --sdk macosx --show-sdk-path); fi
compiler=(swiftc -sdk "$sdk" -target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/modules)
mkdir -p .build
case "${1:-build}" in
test)
    "${compiler[@]}" -D TESTING Sources/*.swift test/Tests.swift -o .build/tests
    .build/tests
    ;;
preview)
    if [[ $# -ne 1 ]]; then echo "Preview uses synthetic data only." >&2; exit 2; fi
    "${compiler[@]}" -D TESTING Sources/*.swift test/Preview.swift -o .build/preview
    .build/preview
    ;;
build)
    dest=PEMScan.app/Contents
    mkdir -p "$dest/MacOS" "$dest/Resources" .build/AppIcon.iconset
    if [[ ! -f "$dest/Resources/AppIcon.icns" || test/Icon.swift -nt "$dest/Resources/AppIcon.icns" ]]; then
        "${compiler[@]}" test/Icon.swift -o .build/icon
        .build/icon
        iconutil -c icns .build/AppIcon.iconset -o "$dest/Resources/AppIcon.icns"
    fi
    cp Info.plist "$dest/Info.plist"
    "${compiler[@]}" Sources/*.swift -o "$dest/MacOS/PEMScan"
    codesign --force --sign - --timestamp=none --options runtime --entitlements App.entitlements PEMScan.app
    codesign --verify --strict --verbose=2 PEMScan.app
    codesign -d --entitlements - PEMScan.app
    ;;
*) echo 'Usage: ./build.sh [build|test|preview]' >&2; exit 2 ;;
esac

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./Scripts/swift.sh build -c release
mkdir -p dist
tmp="$(mktemp -d .build/pack.XXXXXXXX)"
trap 'rm -rf "$tmp"' EXIT
app="$tmp/Dive Max.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$tmp/Icon.iconset"
# Remove the linker's absolute object paths only from our staging copy.
# Keep SwiftPM's original output intact for local debugging.
bin="$app/Contents/MacOS/DiveMax"
cp .build/release/DiveMax "$bin"
if codesign -d "$bin" 2>/dev/null; then codesign --remove-signature "$bin"; fi
xcrun strip -S "$bin"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/LocalModel.py "$app/Contents/Resources/"
plutil -lint "$app/Contents/Info.plist"
swift Scripts/Icon.swift "$tmp/Icon.iconset"
iconutil -c icns -o "$app/Contents/Resources/DiveMax.icns" "$tmp/Icon.iconset"
codesign --force --sign "${DIVE_SIGN_IDENTITY:--}" --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
ditto "$app" "dist/Dive Max.app"
codesign --verify --strict "dist/Dive Max.app"
echo "$PWD/dist/Dive Max.app"

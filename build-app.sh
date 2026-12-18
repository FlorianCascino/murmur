#!/bin/bash
# Builds Murmur.app into ./dist. Usage: ./build-app.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")"
CONFIG="${1:-release}"
swift build -c "$CONFIG" --arch arm64
BIN="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)"
APP="dist/Murmur.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Murmur" "$APP/Contents/MacOS/Murmur"
# SwiftPM resource bundles (FluidAudio ships some)
find "$BIN" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$APP/Contents/Resources/" \;
cp Support/Info.plist "$APP/Contents/Info.plist"
# Stamp the build number so the updater can tell builds apart
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER:-0}" "$APP/Contents/Info.plist"
# Ad-hoc signature so macOS remembers the microphone / system-audio permission
codesign --force --deep --sign - "$APP"
echo "Built $APP"

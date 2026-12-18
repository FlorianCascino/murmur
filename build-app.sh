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
# App icon: Support/AppIcon.png (1024 px) -> AppIcon.icns
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Support/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Support/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
# Stamp the build number so the updater can tell builds apart
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER:-0}" "$APP/Contents/Info.plist"
# Ad-hoc signature so macOS remembers the microphone / system-audio permission
codesign --force --deep --sign - "$APP"
echo "Built $APP"

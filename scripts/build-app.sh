#!/bin/bash
# Builds CalendarSync.app from the Swift package without Xcode (Command Line Tools suffice).
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
APP="build/CalendarSync.app"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"   # "-" = ad-hoc signature

echo "▸ Building (${CONFIG})…"
swift build -c "$CONFIG" --product CalendarSyncApp
swift build -c "$CONFIG" --product calsync
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

echo "▸ Drawing icon…"
mkdir -p build
if [ ! -f build/AppIcon.icns ]; then
  rm -rf build/AppIcon.iconset
  swiftc -O -o build/make-icon scripts/make-icon.swift -framework AppKit 2>/dev/null
  ./build/make-icon build/AppIcon.iconset >/dev/null
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

echo "▸ Assembling ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/CalendarSyncApp" "$APP/Contents/MacOS/CalendarSync"
cp "$BIN_DIR/calsync" "$APP/Contents/MacOS/calsync"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed -e "s/__VERSION__/${VERSION}/" -e "s/__BUILD__/${BUILD_NUMBER}/" scripts/Info.plist > "$APP/Contents/Info.plist"
# The commit it was built from, for the sync journal.
COMMIT="$(git describe --always --dirty 2>/dev/null || echo unknown)"
/usr/libexec/PlistBuddy -c "Add :CalendarSyncCommit string ${COMMIT}" "$APP/Contents/Info.plist" >/dev/null
echo -n "APPL????" > "$APP/Contents/PkgInfo"

echo "▸ Signing…"
codesign --force --deep --sign "$SIGN_IDENTITY" --identifier com.davidwozabal.CalendarSync "$APP"

echo "✓ Built $APP"
echo "  Install with:  make install   (copies to /Applications)"
echo "  CLI:           $APP/Contents/MacOS/calsync"

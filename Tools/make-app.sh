#!/bin/bash
# Assemble a runnable Chipmunk.app from the SwiftPM executable.
# SwiftPM produces a bare binary; macOS apps need a bundle with an
# Info.plist (bundle identifier, executable name) to launch via `open`
# and appear in the Dock / accessibility tree.
#
# Usage: ./Tools/make-app.sh [release]
#   default: Debug build into .build/out/Chipmunk.app
#   release: Release build into .build/out/Chipmunk.app
set -euo pipefail

cd "$(dirname "$0")/.."

# SwiftPM configuration names are lowercase; product paths use title case.
CONFIGURATION="debug"
PRODUCT_DIR="Debug"
if [[ "${1:-}" == "release" ]]; then
    CONFIGURATION="release"
    PRODUCT_DIR="Release"
fi

swift build -c "$CONFIGURATION"

BIN=".build/out/Products/$PRODUCT_DIR/Chipmunk"
APP=".build/out/Chipmunk.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/Chipmunk"
chmod +x "$APP/Contents/MacOS/Chipmunk"

# SwiftMath loads its math fonts from SwiftPM's resource bundle via
# `Bundle.module`. Copy the bundle into the app so the packaged app
# typesets offline instead of looking only in the build directory.
PRODUCTS_DIR=".build/out/Products/$PRODUCT_DIR"
cp -R "$PRODUCTS_DIR/SwiftMath_SwiftMath.bundle" "$APP/Contents/Resources/"

# The app and Dock icon share the same unmodified artwork. Generate the
# standard macOS icon sizes at packaging time, outside the source tree.
cp -R "$PRODUCTS_DIR/Chipmunk_ChipmunkApp.bundle" "$APP/Contents/Resources/"
ICONSET=".build/out/Chipmunk.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Sources/ChipmunkApp/Resources/Chipmunk.png \
        --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" Sources/ChipmunkApp/Resources/Chipmunk.png \
        --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Chipmunk.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Chipmunk</string>
    <key>CFBundleDisplayName</key>
    <string>Chipmunk</string>
    <key>CFBundleIconFile</key>
    <string>Chipmunk.icns</string>
    <key>CFBundleExecutable</key>
    <string>Chipmunk</string>
    <key>CFBundleIdentifier</key>
    <string>com.kdh462009.chipmunk</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>LSUIElement</key>
    <false/>
</dict>
</plist>
PLIST

echo "Built $APP ($CONFIGURATION)"
echo "Launch with: open $APP"

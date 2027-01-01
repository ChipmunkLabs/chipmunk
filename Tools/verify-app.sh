#!/bin/bash
# Verify a local or distribution bundle without querying accounts or Apple.
set -euo pipefail
APP="$1"
CONTENTS="$APP/Contents"
PLIST="$CONTENTS/Info.plist"
RESOURCES="$CONTENTS/Resources"
MATH="$RESOURCES/SwiftMath_SwiftMath.bundle/Contents/Resources/mathFonts.bundle"
ARTWORK="$RESOURCES/Chipmunk_ChipmunkApp.bundle/Contents/Resources"
SOURCE_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

read_value() { plutil -extract "$1" raw -o - "$PLIST"; }
plutil -lint "$PLIST"
[[ "$(read_value CFBundleIdentifier)" == com.kdh462009.chipmunk ]]
[[ "$(read_value CFBundleShortVersionString)" == "$2" ]]
[[ "$(read_value CFBundleVersion)" =~ ^[1-9][0-9]*$ ]]
[[ "$(read_value CFBundleExecutable)" == Chipmunk && -x "$CONTENTS/MacOS/Chipmunk" ]]
[[ -n "$(read_value NSMicrophoneUsageDescription)" && -n "$(read_value NSSpeechRecognitionUsageDescription)" ]]
# Both UTType(exportedAs:) drag payloads belong to this app. A missing
# declaration produces a runtime fault when the sidebar first loads.
[[ "$(read_value UTExportedTypeDeclarations.0.UTTypeIdentifier)" == com.kdh462009.chipmunk.sidebar-project ]]
[[ "$(read_value UTExportedTypeDeclarations.1.UTTypeIdentifier)" == app.chipmunk.sidebar-reorder ]]
for index in 0 1; do
    [[ "$(read_value "UTExportedTypeDeclarations.$index.UTTypeConformsTo.0")" == public.data ]]
done
for privacy_key in NSCalendarsFullAccessUsageDescription NSCalendarsUsageDescription NSRemindersFullAccessUsageDescription NSRemindersUsageDescription; do
    [[ -n "$(read_value "$privacy_key")" ]]
done
for resource in \
    "$RESOURCES/Chipmunk.icns" "$ARTWORK/Chip.png" "$ARTWORK/ChipFur.png" "$ARTWORK/Chipmunk.png" "$ARTWORK/ChipFullBody.png" "$ARTWORK/ChipFullBodyPoses.png" \
    "$RESOURCES/Notices/Chipmunk.txt" "$RESOURCES/Notices/SwiftMath.txt" \
    "$MATH/LICENSE" "$MATH/OFL.txt" "$MATH/GUST-FONT-LICENSE.txt"
do
    if [[ ! -s "$resource" ]]; then echo "Missing $resource" >&2; exit 1; fi
done
[[ -n "$(find "$MATH" -name '*.otf' -print -quit)" ]]
for plush_resource in ChipFullBody.png ChipFullBodyPoses.png; do
    cmp -s "$ARTWORK/$plush_resource" "$SOURCE_ROOT/Sources/ChipmunkApp/Resources/$plush_resource" || {
        echo "Bundled plush artwork differs from source: $plush_resource" >&2; exit 1;
    }
done
STARTER="$ARTWORK/chipmunk-local-mcp-starter.py"
[[ -f "$STARTER" && ! -L "$STARTER" && ! -x "$STARTER" ]] || { echo "Missing or executable local MCP starter resource" >&2; exit 1; }
cmp -s "$STARTER" "$SOURCE_ROOT/Sources/ChipmunkApp/Resources/chipmunk-local-mcp-starter.py" || { echo "Bundled local MCP starter bytes differ from source" >&2; exit 1; }
HARNESS="$ARTWORK/chipmunk-named-unittest.py"
[[ -f "$HARNESS" && ! -L "$HARNESS" && ! -x "$HARNESS" ]] || { echo "Missing or executable exact unittest harness" >&2; exit 1; }
cmp -s "$HARNESS" "$SOURCE_ROOT/Sources/ChipmunkApp/Resources/chipmunk-named-unittest.py" || { echo "Bundled unittest harness differs from source" >&2; exit 1; }
[[ "$(shasum -a 256 "$HARNESS" | awk '{print $1}')" == 6255370683bb88babaa787d1a6b574a26211209c17bd48fdfde755adac36d159 ]]
WORKER="$CONTENTS/XPCServices/ChipmunkIsolatedPython.xpc"
WORKER_FLAG="$(read_value ChipmunkIsolatedPythonAvailable 2>/dev/null || echo false)"
case "$WORKER_FLAG" in
    true|YES|1)
        [[ -d "$WORKER" && ! -L "$WORKER" && -x "$WORKER/Contents/MacOS/Worker" ]]
        [[ "$(plutil -extract CFBundleIdentifier raw -o - "$WORKER/Contents/Info.plist")" == com.kdh462009.chipmunk.isolated-python ]]
        [[ "$(plutil -extract ChipmunkParentBundleIdentifier raw -o - "$WORKER/Contents/Info.plist")" == com.kdh462009.chipmunk ]]
        [[ "$(plutil -extract ChipmunkParentExecutable raw -o - "$WORKER/Contents/Info.plist")" == Chipmunk ]]
        ARCH="$(lipo -archs "$CONTENTS/MacOS/Chipmunk")"
        cmp -s "$HARNESS" "$WORKER/Contents/Resources/named_unittest.py"
        python3 "$SOURCE_ROOT/Tools/IsolatedRunner/prepare-runtime.py" --arch "$ARCH" --verify-bundle "$WORKER"
        codesign --verify --deep --strict "$WORKER"
        python3 - "$WORKER" <<'PYVERIFY'
import plistlib, subprocess, sys
from pathlib import Path
worker=Path(sys.argv[1])
def entitlements(path):
    data=subprocess.run(["/usr/bin/codesign","-d","--entitlements","-","--xml",str(path)],check=True,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL).stdout
    return plistlib.loads(data)
service=entitlements(worker)
allowed={"com.apple.security.app-sandbox","com.apple.developer.team-identifier","com.apple.application-identifier"}
assert service.get("com.apple.security.app-sandbox") is True and set(service)<=allowed
launcher=entitlements(worker/"Contents/MacOS/ChipmunkIsolatedPythonLauncher")
assert launcher.get("com.apple.security.app-sandbox") is True and launcher.get("com.apple.security.inherit") is True
assert set(launcher)<=allowed|{"com.apple.security.inherit"}
PYVERIFY
        ;;
    false|NO|0) [[ ! -e "$WORKER" && ! -L "$WORKER" ]] ;;
    *) echo "Invalid isolated-worker availability metadata" >&2; exit 1 ;;
esac
codesign --verify --deep --strict --verbose=2 "$APP"
echo "Verified Chipmunk $2 ($(read_value CFBundleVersion)), bundled artwork, fonts, notices and exact inert local MCP starter."

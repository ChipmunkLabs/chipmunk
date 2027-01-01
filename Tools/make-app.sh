#!/bin/bash
# Assemble a runnable Chipmunk.app from the SwiftPM executable.
# SwiftPM produces a bare binary; macOS apps need a bundle with an
# Info.plist (bundle identifier, executable name) to launch via `open`
# and appear in the Dock / accessibility tree.
#
# Usage: ./Tools/make-app.sh [release [--candidate]]
#   default: Debug build into .build/out/Chipmunk.app
#   release: Local ad-hoc app in .build/out, or authorized Developer ID app/ZIP/checksum
#            in .build/out/distribution/<version>-<build>
#   release --candidate: Ad-hoc local build and verified ZIP into .build/out/v1
#
# Signing and notarization:
#   Debug builds are ad-hoc signed by default so the assembled bundle has a
#   valid signature. Set CODESIGN_IDENTITY (for example, "Developer ID
#   Application: ...") to sign with a distribution identity.
#   Release builds require CODESIGN_IDENTITY; pass CODESIGN_IDENTITY=- only
#   for an ad-hoc local preview, not an Apple-trusted customer build.
#   With a Developer ID identity, set NOTARYTOOL_PROFILE to a notarytool
#   keychain profile to submit, staple, and validate the app. Release builds
#   with a Developer ID identity require that profile, CHIPMUNK_RELEASE_TEAM_ID
#   and CHIPMUNK_RELEASE_SIGNER_NAME, matching the full certificate label.
set -euo pipefail

cd "$(dirname "$0")/.."
source Tools/package-publish.sh
source Tools/release-signing.sh

VERSION="1.0.0"
BUILD_NUMBER="100"
CONFIGURATION="debug"
IS_RELEASE=0
CANDIDATE=0
DISTRIBUTION=0
OUT=".build/out"
if [[ "$#" -gt 0 ]]; then
    if [[ "$1" != release || "$#" -gt 2 || ( "$#" == 2 && "$2" != --candidate ) ]]; then
        echo "Usage: $0 [release [--candidate]]" >&2
        exit 2
    fi
    CONFIGURATION="release"
    IS_RELEASE=1
    if [[ "$#" == 2 ]]; then
        CANDIDATE=1
        OUT="$OUT/v1"
    fi
fi

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ "$CANDIDATE" == 1 && ( "$SIGN_IDENTITY" != "-" || -n "${NOTARYTOOL_PROFILE:-}" ) ]]; then
    echo "The local candidate requires CODESIGN_IDENTITY=- and no notary profile." >&2
    exit 1
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
    if [[ "$IS_RELEASE" == 1 ]]; then
        echo "Release packaging requires CODESIGN_IDENTITY (for example, 'Developer ID Application: ...'). Use CODESIGN_IDENTITY=- for a local-only ad-hoc release build." >&2
        exit 1
    fi
    SIGN_IDENTITY="-"
fi

if [[ "$SIGN_IDENTITY" == "-" && -n "${NOTARYTOOL_PROFILE:-}" ]]; then
    echo "NOTARYTOOL_PROFILE requires a Developer ID signing identity; ad-hoc builds cannot be notarized." >&2
    exit 1
fi

if [[ "$SIGN_IDENTITY" != "-" ]]; then
    if [[ "$IS_RELEASE" != 1 ]]; then
        echo "Developer ID signing is only available for an explicit distribution release." >&2
        exit 1
    fi
    release_signing_policy "$SIGN_IDENTITY" "${CHIPMUNK_RELEASE_TEAM_ID:-}" "${CHIPMUNK_RELEASE_SIGNER_NAME:-}" "${NOTARYTOOL_PROFILE:-}"
fi

# Keep a signed release set separate: later debug/local builds must not
# replace the published app while leaving a distribution ZIP beside it.
if [[ "$IS_RELEASE" == 1 && "$SIGN_IDENTITY" != "-" ]]; then
    DISTRIBUTION=1
    OUT="$OUT/distribution/$VERSION-$BUILD_NUMBER"
fi

swift build -c "$CONFIGURATION"

PRODUCTS_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"
BIN="$PRODUCTS_DIR/Chipmunk"
mkdir -p "$OUT"
STAGE="$(mktemp -d "$OUT/.assemble.XXXXXX")"
APP="$STAGE/Chipmunk.app"
NOTARY_WORK=""
cleanup() {
    local status=$?
    trap - EXIT
    # Retain both package sets if the rollback itself encounters a filesystem
    # error. Do not discard the only previous copy to make cleanup look clean.
    if [[ "$PACKAGE_ACTIVE" == 1 ]] && ! package_rollback; then
        echo "Recover the previous candidate from $STAGE before retrying." >&2
        if [[ -n "$NOTARY_WORK" ]]; then rm -rf "$NOTARY_WORK"; fi
        exit 1
    fi
    rm -rf "$STAGE"
    if [[ -n "$NOTARY_WORK" ]]; then rm -rf "$NOTARY_WORK"; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Notices"
cp LICENSE "$APP/Contents/Resources/Notices/Chipmunk.txt"
cp .build/checkouts/SwiftMath/LICENSE "$APP/Contents/Resources/Notices/SwiftMath.txt"

cp "$BIN" "$APP/Contents/MacOS/Chipmunk"
chmod +x "$APP/Contents/MacOS/Chipmunk"

# SwiftMath loads its math fonts from SwiftPM's resource bundle via
# `Bundle.module`. Copy the bundle into the app so the packaged app
# typesets offline instead of looking only in the build directory.
cp -R "$PRODUCTS_DIR/SwiftMath_SwiftMath.bundle" "$APP/Contents/Resources/"

# The app and Dock icon share the same unmodified artwork. Generate the
# standard macOS icon sizes at packaging time, outside the source tree.
cp -R "$PRODUCTS_DIR/Chipmunk_ChipmunkApp.bundle" "$APP/Contents/Resources/"
ICONSET="$STAGE/Chipmunk.iconset"
mkdir -p "$ICONSET"
xcrun swiftc Sources/ChipmunkApp/AppIconRenderer.swift Tools/MakeAppIcon.swift \
    -o "$STAGE/MakeAppIcon"
"$STAGE/MakeAppIcon" Sources/ChipmunkApp/Resources/Chipmunk.png "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Chipmunk.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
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
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Donghui Kim</string>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>com.kdh462009.chipmunk.sidebar-project</string>
            <key>UTTypeDescription</key><string>Chipmunk sidebar project</string>
            <key>UTTypeConformsTo</key><array><string>public.data</string></array>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>app.chipmunk.sidebar-reorder</string>
            <key>UTTypeDescription</key><string>Chipmunk sidebar tool</string>
            <key>UTTypeConformsTo</key><array><string>public.data</string></array>
        </dict>
    </array>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Hold to talk in Scratchpad to dictate a command for the selected text.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Transcribe a Scratchpad command on this Mac so you can review it before editing.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Connect explicitly to your calendars, review events in one chosen calendar and create a single item you approve.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>Connect explicitly to your calendars, review events in one chosen calendar and create a single item you approve.</string>
    <key>NSRemindersFullAccessUsageDescription</key>
    <string>Connect explicitly to your reminder lists, review due items in one chosen list and create a single reminder you approve.</string>
    <key>NSRemindersUsageDescription</key>
    <string>Connect explicitly to your reminder lists, review due items in one chosen list and create a single reminder you approve.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>LSUIElement</key>
    <false/>
</dict>
</plist>
PLIST

plutil -lint "$APP/Contents/Info.plist" Tools/Chipmunk.entitlements
if [[ "$CANDIDATE" == 1 ]]; then
    plutil -insert ChipmunkBuildChannel -string "Local release candidate" "$APP/Contents/Info.plist"
fi

CODESIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
if [[ "$DISTRIBUTION" == 1 && -n "${CODESIGN_KEYCHAIN:-}" ]]; then
    CODESIGN_ARGS+=(--keychain "$CODESIGN_KEYCHAIN")
fi
APP_CODESIGN_ARGS=("${CODESIGN_ARGS[@]}")
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    CODESIGN_ARGS+=(--timestamp=none)
    APP_CODESIGN_ARGS+=(--timestamp=none)
    if [[ "$CANDIDATE" == 1 ]]; then
        APP_CODESIGN_ARGS+=(--options runtime --entitlements Tools/Chipmunk.entitlements)
    fi
else
    CODESIGN_ARGS+=(--timestamp)
    APP_CODESIGN_ARGS+=(--options runtime --timestamp --entitlements Tools/Chipmunk.entitlements)
fi

# The worker is a separately App Sandbox-signed nested service. Builds
# without its verified pinned cache remain functional for trusted checks.
bash Tools/IsolatedRunner/build-runner.sh "$APP" "$SIGN_IDENTITY"
echo "Signing $APP with identity: $SIGN_IDENTITY"
# Sign nested bundles first, then the outer app bundle (avoid --deep signing).
for NESTED_BUNDLE in \
    "$APP/Contents/Resources/SwiftMath_SwiftMath.bundle" \
    "$APP/Contents/Resources/Chipmunk_ChipmunkApp.bundle"
do
    codesign "${CODESIGN_ARGS[@]}" "$NESTED_BUNDLE"
done
codesign "${APP_CODESIGN_ARGS[@]}" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
echo "Signature verified."

if [[ -n "${NOTARYTOOL_PROFILE:-}" ]]; then
    NOTARY_WORK="$(mktemp -d "${TMPDIR:-/tmp}/Chipmunk-notarize.XXXXXX")"
    NOTARY_ZIP="$NOTARY_WORK/Chipmunk.zip"
    ditto -c -k --keepParent "$APP" "$NOTARY_ZIP"
    release_verify_signature "$APP" "$SIGN_IDENTITY" "$CHIPMUNK_RELEASE_TEAM_ID"
    NOTARY_ARGS=(--keychain-profile "$NOTARYTOOL_PROFILE")
    if [[ -n "${NOTARYTOOL_KEYCHAIN:-}" ]]; then
        NOTARY_ARGS+=(--keychain "$NOTARYTOOL_KEYCHAIN")
    fi
    RECEIPT="$NOTARY_WORK/receipt.json"
    if ! xcrun notarytool submit "$NOTARY_ZIP" "${NOTARY_ARGS[@]}" --wait --timeout 45m --output-format json > "$RECEIPT"; then
        echo "Notarization did not complete successfully. Investigate the submission before retrying." >&2
        plutil -extract id raw -o - "$RECEIPT" 2>/dev/null || true
        exit 1
    fi
    if ! release_notary_accepted "$RECEIPT"; then
        plutil -extract id raw -o - "$RECEIPT" 2>/dev/null || true
        exit 1
    fi
    SUBMISSION_ID="$(plutil -extract id raw -o - "$RECEIPT")"
    [[ "$SUBMISSION_ID" =~ ^[A-Fa-f0-9-]{36}$ ]]
    echo "Apple notary submission: $SUBMISSION_ID"
    xcrun notarytool log "$SUBMISSION_ID" "${NOTARY_ARGS[@]}" "$NOTARY_WORK/log.json"
    # This is Apple's non-secret submission log; keep it available to review.
    cp "$NOTARY_WORK/log.json" "$STAGE/Chipmunk-notary-log.json"
    xcrun stapler staple "$APP"
    release_verify_notarized "$APP" "$SIGN_IDENTITY" "$CHIPMUNK_RELEASE_TEAM_ID"
    echo "Notarization and Gatekeeper verification passed."
elif [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "Warning: $APP is ad-hoc signed and is not an Apple-trusted customer release. Set CODESIGN_IDENTITY and NOTARYTOOL_PROFILE for a notarized release." >&2
fi

# Archive the final bundle, not the pre-staple submission ZIP. Prove that
# extracting the archive preserves the signed resources and, for distribution,
# the notarization ticket before moving any of the previous package aside.
verify_distribution() {
    release_verify_notarized "$1" "$SIGN_IDENTITY" "$CHIPMUNK_RELEASE_TEAM_ID"
}
bash Tools/verify-app.sh "$APP" "$VERSION"
PACKAGE_ARTIFACTS=(Chipmunk.app)
if [[ "$CANDIDATE" == 1 || "$DISTRIBUTION" == 1 ]]; then
    if [[ "$CANDIDATE" == 1 ]]; then
        ZIP_NAME="Chipmunk-$VERSION-$(uname -m)-local.zip"
    else
        ZIP_NAME="Chipmunk-$VERSION-$BUILD_NUMBER-$(uname -m).zip"
    fi
    ditto -c -k --keepParent "$APP" "$STAGE/$ZIP_NAME"
    ditto -x -k "$STAGE/$ZIP_NAME" "$STAGE/unpacked"
    bash Tools/verify-app.sh "$STAGE/unpacked/Chipmunk.app" "$VERSION"
    diff -qr "$APP" "$STAGE/unpacked/Chipmunk.app"
    if [[ "$DISTRIBUTION" == 1 ]]; then
        verify_distribution "$STAGE/unpacked/Chipmunk.app"
    fi
    (cd "$STAGE" && shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256")
    PACKAGE_ARTIFACTS+=("$ZIP_NAME" "$ZIP_NAME.sha256")
    if [[ "$DISTRIBUTION" == 1 ]]; then
        PACKAGE_ARTIFACTS+=(Chipmunk-notary-log.json)
    fi
fi

# Keep the old app/archive/checksum until the final published artifacts have
# passed verification. The existing EXIT trap restores them on any failure.
package_install "$OUT" "$STAGE" "${PACKAGE_ARTIFACTS[@]}"
APP="$OUT/Chipmunk.app"
bash Tools/verify-app.sh "$APP" "$VERSION"
if [[ "$CANDIDATE" == 1 || "$DISTRIBUTION" == 1 ]]; then
    (cd "$OUT" && shasum -a 256 -c "$ZIP_NAME.sha256")
    diff -qr "$APP" "$STAGE/unpacked/Chipmunk.app"
    if [[ "$DISTRIBUTION" == 1 ]]; then
        verify_distribution "$APP"
    fi
fi
package_commit
echo "Built $APP ($CONFIGURATION)"
echo "Launch with: open $APP"
if [[ "$CANDIDATE" == 1 || "$DISTRIBUTION" == 1 ]]; then
    echo "Verified archive: $OUT/$ZIP_NAME"
    echo "Checksum: $OUT/$ZIP_NAME.sha256"
fi

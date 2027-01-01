#!/bin/bash
# Customer archive verification. Never reads certificates, signs, or submits.
set -euo pipefail
cd "$(dirname "$0")/.."
source Tools/release-signing.sh
if [[ $# != 1 ]]; then
    echo "Usage: bash Tools/verify-distribution.sh <distribution archive>" >&2
    exit 2
fi
archive="$1"
directory="$(cd "$(dirname "$archive")" && pwd)"
name="$(basename "$archive")"
[[ "$name" =~ ^Chipmunk-1\.0\.0-100-(arm64|x86_64)\.zip$ ]] || { echo "Not a named Chipmunk customer archive." >&2; exit 1; }
release_signing_policy "${CODESIGN_IDENTITY:-}" "${CHIPMUNK_RELEASE_TEAM_ID:-}" "${CHIPMUNK_RELEASE_SIGNER_NAME:-}" "verification-only"
[[ ! -e "$directory/.publish-lock" ]] || { echo "Package transaction is in progress." >&2; exit 1; }
(cd "$directory" && shasum -a 256 "$name" | cmp - "$name.sha256")
temporary="$(mktemp -d "${TMPDIR:-/tmp}/Chipmunk-distribution-check.XXXXXX")"
trap 'rm -rf "$temporary"' EXIT
ditto -x -k "$directory/$name" "$temporary"
app="$temporary/Chipmunk.app"
bash Tools/verify-app.sh "$app" 1.0.0
plist="$app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleVersion raw -o - "$plist")" == 100 ]]
if plutil -extract ChipmunkBuildChannel raw -o - "$plist" >/dev/null 2>&1; then
    echo "Local or unknown build channel is not a customer archive." >&2; exit 1
fi
case "$name" in
    *-arm64.zip) [[ "$(lipo -archs "$app/Contents/MacOS/Chipmunk")" == arm64 ]] ;;
    *-x86_64.zip) [[ "$(lipo -archs "$app/Contents/MacOS/Chipmunk")" == x86_64 ]] ;;
esac
# Pin the complete entitlement set, so debugging or trust-bypass entitlements
# cannot accidentally pass a customer release verification.
codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -convert xml1 -o "$temporary/actual.plist" -
plutil -convert xml1 -o "$temporary/expected.plist" Tools/Chipmunk.entitlements
cmp "$temporary/expected.plist" "$temporary/actual.plist"
release_verify_notarized "$app" "$CODESIGN_IDENTITY" "$CHIPMUNK_RELEASE_TEAM_ID"
[[ ! -e "$directory/.publish-lock" ]]
echo "Verified SHA-256, exact signed resources, architecture, expected entitlements, Apple Developer ID and notarization."

#!/bin/bash
# Local arm64 review only. Never submit or inspect a signing account.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--launch" && "$1" != "--isolated" && "$1" != "--local-startup" ) ]]; then
    echo "Usage: bash Tools/verify-candidate.sh [--launch|--isolated|--local-startup]" >&2
    exit 2
fi
version=1.0.0
directory=.build/out/v1
archive="Chipmunk-$version-arm64-local.zip"
if [[ -e "$directory/.publish-lock" ]]; then
    echo "Candidate publication or recovery is in progress; verify after it finishes." >&2
    exit 1
fi
temporary="$(mktemp -d "$directory/.check.XXXXXX")"
trap 'rm -rf "$temporary"' EXIT
(cd "$directory" && shasum -a 256 "$archive" | cmp - "$archive.sha256")
ditto -x -k "$directory/$archive" "$temporary"
app="$temporary/Chipmunk.app"
executable="$app/Contents/MacOS/Chipmunk"
plist="$app/Contents/Info.plist"
bash Tools/verify-app.sh "$app" "$version"
published="$directory/Chipmunk.app"
bash Tools/verify-app.sh "$published" "$version"
# Both bundles must pass strict signature/resource verification; matching
# executables alone would allow stale or mismatched signed artwork/notices.
diff -qr "$app" "$published"
[[ "$(plutil -extract ChipmunkBuildChannel raw -o - "$plist")" == "Local release candidate" ]]
[[ "$(plutil -extract CFBundleVersion raw -o - "$plist")" == 100 ]]
[[ "$(plutil -extract NSHumanReadableCopyright raw -o - "$plist")" == "Copyright © 2026 Donghui Kim" ]]
[[ "$(plutil -extract LSMinimumSystemVersion raw -o - "$plist")" == 13.0 ]]
[[ "$(lipo -archs "$executable")" == arm64 ]]
xcrun vtool -show-build "$executable" | grep -E 'minos +13\.0$'
otool -l "$executable" | awk '
    $1 == "cmd" { type = $2 }
    $1 == "name" && $2 ~ /FoundationModels.framework/ { seen = 1; weak = type == "LC_LOAD_WEAK_DYLIB" }
    END { exit !(seen && weak) }'
codesign -dvvv "$app" 2>&1 | grep -E 'flags=.*\(adhoc,runtime\)'
codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -convert xml1 -o "$temporary/embedded.plist" -
plutil -convert xml1 -o "$temporary/expected.plist" Tools/Chipmunk.entitlements
cmp "$temporary/expected.plist" "$temporary/embedded.plist"
if [[ -e "$directory/.publish-lock" ]]; then
    echo "Candidate changed while being verified; retry after publication." >&2
    exit 1
fi
echo "Verified the local ZIP and published app: matching bundle contents, strict signatures and resources, deployment target, weak framework link and hardened signature."
if [[ ${1:-} == "--launch" ]]; then
    xcrun swiftc Tools/SmokeLaunch.swift -o "$temporary/SmokeLaunch"
    "$temporary/SmokeLaunch" "$app"
elif [[ ${1:-} == "--isolated" ]]; then
    python3 Tools/IsolatedRunner/verify-isolated-worker.py "$app"
elif [[ ${1:-} == "--local-startup" ]]; then
    python3 Tools/verify-local-startup.py "$app"
fi

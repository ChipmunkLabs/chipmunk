#!/bin/bash
# Stage into a new Chipmunk app assembly, never an installed app/user library.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
APP="$1"
IDENTITY="$2"
MODE="${CHIPMUNK_ISOLATED_RUNNER:-auto}"
CACHE="${CHIPMUNK_ISOLATED_PYTHON_CACHE:-$ROOT/.build/isolated-python-cache}"
ARCH="$(/usr/bin/uname -m)"
case "$MODE" in auto|require|off) ;; *) echo "Invalid CHIPMUNK_ISOLATED_RUNNER mode" >&2; exit 1;; esac
if [[ "$MODE" == off ]]; then
    /usr/bin/plutil -insert ChipmunkIsolatedPythonAvailable -bool NO "$APP/Contents/Info.plist"
    exit 0
fi
if ! python3 "$HERE/prepare-runtime.py" --arch "$ARCH" --cache "$CACHE" --check-cache; then
    if [[ "$MODE" == require ]]; then echo "Run Tools/IsolatedRunner/prepare-runtime.py --fetch before building the required isolated runner." >&2; exit 1; fi
    /usr/bin/plutil -insert ChipmunkIsolatedPythonAvailable -bool NO "$APP/Contents/Info.plist"
    echo "Optional isolated Python worker was not bundled: verified pinned runtime cache missing." >&2
    exit 0
fi
XPC="$APP/Contents/XPCServices/ChipmunkIsolatedPython.xpc"
[[ ! -e "$XPC" && ! -L "$XPC" ]]
mkdir -p "$XPC/Contents/MacOS" "$XPC/Contents/Resources"
cp "$HERE/Info.plist" "$XPC/Contents/Info.plist"
cp "$ROOT/Sources/ChipmunkApp/Resources/chipmunk-named-unittest.py" "$XPC/Contents/Resources/named_unittest.py"
TARGET="$ARCH-apple-macos13.0"
swiftc -O -swift-version 6 -target "$TARGET" -module-name ChipmunkIsolatedWorker \
    "$ROOT/Sources/ChipmunkCore/IsolatedPythonWire.swift" "$HERE/JobFolder.swift" \
    "$HERE/BoundedChild.swift" "$HERE/WorkerRuntime.swift" "$HERE/WorkerMain.swift" \
    -o "$XPC/Contents/MacOS/Worker"
clang -O2 -Wall -Wextra -Werror -mmacosx-version-min=13.0 -arch "$ARCH" "$HERE/LimitExec.c" \
    -o "$XPC/Contents/MacOS/ChipmunkIsolatedPythonLauncher"
RUNTIME="$XPC/Contents/Resources/PythonRuntime"
python3 "$HERE/prepare-runtime.py" --arch "$ARCH" --cache "$CACHE" --stage "$RUNTIME"

SIGN_ARGS=(--force --sign "$IDENTITY")
if [[ -n "${CODESIGN_KEYCHAIN:-}" ]]; then SIGN_ARGS+=(--keychain "$CODESIGN_KEYCHAIN"); fi
if [[ "$IDENTITY" != "-" ]]; then SIGN_ARGS+=(--options runtime --timestamp); fi
/usr/bin/codesign "${SIGN_ARGS[@]}" "$RUNTIME/bin/python3.13"
/usr/bin/codesign "${SIGN_ARGS[@]}" "$RUNTIME/lib/libpython3.13.dylib"
while IFS= read -r -d '' LIB; do
    /usr/bin/codesign "${SIGN_ARGS[@]}" "$LIB"
done < <(/usr/bin/find "$RUNTIME/lib/python3.13/lib-dynload" -type f -name '*.so' -print0)
/usr/bin/codesign "${SIGN_ARGS[@]}" --entitlements "$HERE/Inherit.entitlements" "$XPC/Contents/MacOS/ChipmunkIsolatedPythonLauncher"
python3 "$HERE/prepare-runtime.py" --arch "$ARCH" --manifest "$XPC"
/usr/bin/codesign "${SIGN_ARGS[@]}" --entitlements "$HERE/Sandbox.entitlements" "$XPC"
/usr/bin/codesign --verify --deep --strict "$XPC"
python3 "$HERE/prepare-runtime.py" --arch "$ARCH" --verify-bundle "$XPC"
/usr/bin/plutil -insert ChipmunkIsolatedPythonAvailable -bool YES "$APP/Contents/Info.plist"
echo "Bundled and verified separately sandboxed Python worker ($ARCH, CPython 3.13.18)."

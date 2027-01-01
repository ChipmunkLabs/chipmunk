#!/bin/bash
# Reproducible Mac qualification without live inference, provider credentials,
# external accounts, a customer library or physical-device pairing.
set -euo pipefail
cd "$(dirname "$0")/.."
configuration=debug
fixtures=0
layouts=0
mcp=0
java=0
usage() {
    cat <<'EOF'
Usage: bash Tools/qualify-local.sh [--release] [--toolchain-fixtures] [--native-layouts] [--mcp-starter] [--java-catalog-fixture]

The default runs the ordinary macOS test suites serially, then starts fresh
processes for parallel Code Subagents and network fixture suites. It does not make model/paid-provider
calls. Optional flags enable only disposable local fixtures. Toolchain
fixtures require the appropriate local SDKs and dependencies; a missing
prerequisite is reported rather than downloaded. Java catalog fixture also
runs both catalog and ordinary JUnit checks with these explicit local paths:
  CHIPMUNK_GRADLE_EXECUTABLE
  CHIPMUNK_JUNIT_JAR
  CHIPMUNK_HAMCREST_JAR
Native layout tests open synthetic fixture windows and may briefly use the
current Mac desktop; they do not open the normal Chipmunk library.
EOF
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --release) configuration=release ;;
        --toolchain-fixtures) fixtures=1 ;;
        --native-layouts) layouts=1 ;;
        --mcp-starter) mcp=1 ;;
        --java-catalog-fixture) java=1 ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done
gradle="${CHIPMUNK_GRADLE_EXECUTABLE:-}"
junit="${CHIPMUNK_JUNIT_JAR:-}"
hamcrest="${CHIPMUNK_HAMCREST_JAR:-}"
for variable in $(env | sed -n 's/^\(CHIPMUNK_[A-Z0-9_]*\)=.*/\1/p'); do unset "$variable"; done
if [[ "$fixtures" == 1 ]]; then
    export CHIPMUNK_NODE_NAMED_FIXTURE=1 CHIPMUNK_CLIPPY_FIXTURE=1 CHIPMUNK_CATALOG_LIVE=1 CHIPMUNK_QUALIFIED_CATALOG_LIVE=1
    export CHIPMUNK_DOTNET_FIXTURE=1 CHIPMUNK_RUST_FIXTURE=1 CHIPMUNK_SWIFT_FIXTURE=1 CHIPMUNK_QUALITY_FIXTURE=1 CHIPMUNK_QUALITY_GUIDED_FIXTURE=1
fi
if [[ "$layouts" == 1 ]]; then
    export CHIPMUNK_CODING_NAV_LAYOUT=1 CHIPMUNK_PHONE_SHARE_LAYOUT=1 CHIPMUNK_AGENT_RENDER=1 CHIPMUNK_GIT_UX_LAYOUT=1 CHIPMUNK_GIT_WORKSPACE_LAYOUT=1 CHIPMUNK_GIT_REF_SEARCH_LAYOUT=1
    export CHIPMUNK_MENU_LAYOUT=1 CHIPMUNK_SETTINGS_LAYOUT=1 CHIPMUNK_DESKTOP_REFINEMENT_LAYOUT=1 CHIPMUNK_DEVICE_LAYOUT=1
    export CHIPMUNK_PET_LAYOUT=1 CHIPMUNK_POLISH_LAYOUT=1 CHIPMUNK_HOUR_SPRINT_LAYOUT=1 CHIPMUNK_THREE_HOUR_ROOT_LAYOUT=1 CHIPMUNK_POLISH_RENDER=1
fi
if [[ "$mcp" == 1 ]]; then export CHIPMUNK_MCP_STARTER_LIVE=1; fi
if [[ "$java" == 1 ]]; then
    if [[ "$gradle" != /* || "$junit" != /* || "$hamcrest" != /* || ! -x "$gradle" || ! -f "$junit" || ! -f "$hamcrest" ]]; then
        echo "Supply the three absolute local Java fixture paths; no dependency was fetched." >&2
        exit 2
    fi
    export CHIPMUNK_JAVA_CATALOG_LIVE=1 CHIPMUNK_GRADLE_LIVE=1 CHIPMUNK_GRADLE_EXECUTABLE="$gradle" CHIPMUNK_JUNIT_JAR="$junit" CHIPMUNK_HAMCREST_JAR="$hamcrest"
fi
printf '\nMac app and Core (%s)\n' "$configuration"
swift test -c "$configuration" --no-parallel --skip 'WorkspaceSyncTests|MacLinkTests|DeviceLinkTests|ProjectSubagentParallelTests|ZZDesignCompareTests'
printf '\nFresh parallel Code Subagents fixture process (%s)\n' "$configuration"
swift test -c "$configuration" --skip-build --no-parallel --filter ProjectSubagentParallelTests
printf '\nFresh network fixture process (%s)\n' "$configuration"
swift test -c "$configuration" --skip-build --no-parallel --filter 'WorkspaceSyncTests|MacLinkTests|DeviceLinkTests'
printf '\nLocal split qualification completed. Opt-in skips are not executed passes.\n'

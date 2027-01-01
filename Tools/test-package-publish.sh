#!/bin/bash
# Synthetic file transactions only. No Swift build, signing, notarization,
# actual app launches, or changes to the real candidate output directory.
set -euo pipefail
cd "$(dirname "$0")/.."
source Tools/package-publish.sh
fixture="$(mktemp -d "${TMPDIR:-/tmp}/chipmunk-package-test.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
archive=Chipmunk-1.0.0-arm64-local.zip
names=(Chipmunk.app "$archive" "$archive.sha256")

prepare_case() {
    local label="$1" prior="$2"
    out="$fixture/$label"
    mkdir "$out"
    stage="$(mktemp -d "$out/.assemble.XXXXXX")"
    mkdir "$stage/Chipmunk.app"
    printf new > "$stage/Chipmunk.app/marker"
    printf new > "$stage/$archive"
    printf new > "$stage/$archive.sha256"
    if [[ "$prior" == yes ]]; then
        mkdir "$out/Chipmunk.app"
        printf old > "$out/Chipmunk.app/marker"
        printf old > "$out/$archive"
        printf old > "$out/$archive.sha256"
    fi
}

assert_set() {
    local dir="$1" expected="$2"
    [[ "$(cat "$dir/Chipmunk.app/marker")" == "$expected" ]]
    [[ "$(cat "$dir/$archive")" == "$expected" ]]
    [[ "$(cat "$dir/$archive.sha256")" == "$expected" ]]
}
assert_empty_output() {
    local name
    for name in "${names[@]}"; do ! package_exists "$1/$name" || return 1; done
}
assert_unlocked() { [[ ! -e "$1/.publish-lock" ]]; }

prepare_case commit yes
package_install "$out" "$stage" "${names[@]}"
assert_set "$out" new
assert_set "$stage/.previous-package" old
package_commit
assert_set "$out" new
assert_unlocked "$out"
echo "PASS: complete previous set retained until commit."

prepare_case validation-failure yes
package_install "$out" "$stage" "${names[@]}"
assert_set "$out" new
# A subsequent checksum or bundle verification failed.
package_rollback
assert_set "$out" old
assert_set "$stage" new
assert_unlocked "$out"
echo "PASS: failed post-install verification restores matching previous set."

# Fail one specific staged move after the new app has already been installed.
package_move() {
    if [[ "$1" == "$stage/$archive" && "$2" == "$out/$archive" ]]; then return 1; fi
    /bin/mv "$1" "$2"
}
prepare_case partial-existing yes
if package_install "$out" "$stage" "${names[@]}"; then echo "Expected move failure" >&2; exit 1; fi
[[ "$(cat "$out/Chipmunk.app/marker")" == new ]]
package_rollback
assert_set "$out" old
assert_set "$stage" new
assert_unlocked "$out"
echo "PASS: partial installation cannot leave a new app beside an old ZIP."

prepare_case partial-first no
if package_install "$out" "$stage" "${names[@]}"; then echo "Expected first-install failure" >&2; exit 1; fi
package_rollback
assert_empty_output "$out"
assert_set "$stage" new
assert_unlocked "$out"
echo "PASS: failed first installation leaves no misleading partial release."

package_move() { /bin/mv "$1" "$2"; }
prepare_case locked yes
mkdir "$out/.publish-lock"
printf other > "$out/.publish-lock/stage"
if package_install "$out" "$stage" "${names[@]}"; then echo "Expected lock rejection" >&2; exit 1; fi
assert_set "$out" old
assert_set "$stage" new
[[ "$(cat "$out/.publish-lock/stage")" == other ]]
echo "PASS: a concurrent or interrupted publication is not overwritten."

prepare_case missing yes
rm "$stage/$archive.sha256"
if package_install "$out" "$stage" "${names[@]}"; then echo "Expected missing-artifact rejection" >&2; exit 1; fi
assert_set "$out" old
assert_unlocked "$out"
echo "PASS: incomplete staged set is rejected before modifying previous files."

# An unexpected second writer appears while recovering. Preserve backup and
# lock instead of erasing the only valid previous artifact set.
prepare_case unsafe-rollback yes
package_install "$out" "$stage" "${names[@]}"
/bin/mv "$out/$archive" "$stage/$archive"
printf unexpected > "$out/$archive"
if package_rollback; then echo "Expected fail-closed rollback" >&2; exit 1; fi
[[ "$(cat "$stage/.previous-package/$archive")" == old ]]
[[ "$(cat "$out/$archive")" == unexpected ]]
[[ -d "$out/.publish-lock" ]]
echo "PASS: ambiguous rollback retains the previous file and publication lock."
echo "7 package publication checks passed."

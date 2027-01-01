#!/bin/bash
# Local package output transaction. Source from make-app.sh; this script
# never builds, signs, launches or submits an app. Keep the previous complete
# artifact set until every staged file has moved and the caller verifies it.
# Compatible with the system Bash 3.2 on macOS.
PACKAGE_ACTIVE=0
PACKAGE_OUT=""
PACKAGE_STAGE=""
PACKAGE_BACKUP=""
PACKAGE_LOCK=""

package_exists() { [[ -e "$1" || -L "$1" ]]; }
package_move() { /bin/mv "$1" "$2"; }

package_release_lock() {
    /bin/rm -f "$PACKAGE_LOCK/stage" && /bin/rmdir "$PACKAGE_LOCK"
}

package_install() {
    local out="$1" stage="$2" name
    shift 2
    [[ "$PACKAGE_ACTIVE" == 0 && $# -gt 0 && -d "$out" && -d "$stage" ]] || return 1
    case "$stage" in "$out"/.assemble.*) ;; *) echo "Invalid package staging directory." >&2; return 1 ;; esac
    for name in "$@"; do
        case "$name" in *'/'*|''|.*) echo "Invalid staged artifact name." >&2; return 1 ;; esac
        if ! package_exists "$stage/$name" || [[ -L "$stage/$name" ]]; then
            echo "Missing or redirected staged artifact: $name" >&2
            return 1
        fi
    done
    PACKAGE_OUT="$out"
    PACKAGE_STAGE="$stage"
    PACKAGE_BACKUP="$stage/.previous-package"
    PACKAGE_LOCK="$out/.publish-lock"
    PACKAGE_NAMES=("$@")
    if ! /bin/mkdir "$PACKAGE_LOCK" 2>/dev/null; then
        echo "Package publication is already active or was interrupted. Keep the existing artifacts and inspect $PACKAGE_LOCK." >&2
        return 1
    fi
    PACKAGE_ACTIVE=1
    if ! printf '%s\n' "$stage" > "$PACKAGE_LOCK/stage" || ! /bin/mkdir "$PACKAGE_BACKUP"; then
        return 1
    fi
    # Withdraw the complete previous set first. A failed move returns to
    # the caller's rollback trap; no previously valid file is overwritten.
    for name in "${PACKAGE_NAMES[@]}"; do
        if package_exists "$out/$name"; then
            package_move "$out/$name" "$PACKAGE_BACKUP/$name" || return 1
        fi
    done
    for name in "${PACKAGE_NAMES[@]}"; do
        if package_exists "$out/$name"; then
            echo "Package output changed during publication: $name" >&2
            return 1
        fi
        package_move "$stage/$name" "$out/$name" || return 1
    done
}

package_rollback() {
    local name failed=0
    [[ "$PACKAGE_ACTIVE" == 1 ]] || return 0
    for name in "${PACKAGE_NAMES[@]}"; do
        # If the verified staged input is absent, it was moved to output.
        # Put it back into staging before restoring its predecessor. If a
        # different writer supplied a destination, do not replace it.
        if ! package_exists "$PACKAGE_STAGE/$name"; then
            if package_exists "$PACKAGE_OUT/$name"; then
                package_move "$PACKAGE_OUT/$name" "$PACKAGE_STAGE/$name" || { failed=1; continue; }
            else
                echo "A published artifact disappeared: $name" >&2
                failed=1; continue
            fi
        fi
        if package_exists "$PACKAGE_BACKUP/$name"; then
            if package_exists "$PACKAGE_OUT/$name"; then
                echo "Refusing to overwrite an unexpected destination during recovery: $name" >&2
                failed=1; continue
            fi
            package_move "$PACKAGE_BACKUP/$name" "$PACKAGE_OUT/$name" || { failed=1; continue; }
        fi
    done
    if [[ "$failed" != 0 ]]; then
        echo "Package rollback could not finish. Retaining the previous files, staging directory, and lock: $PACKAGE_STAGE" >&2
        return 1
    fi
    package_release_lock || return 1
    PACKAGE_ACTIVE=0
}

package_commit() {
    [[ "$PACKAGE_ACTIVE" == 1 ]] || return 1
    # The caller has verified the installed set. It is safe to retain if the
    # lock itself cannot be removed; never roll back a verified set while a
    # second writer could be acquiring the released lock.
    PACKAGE_ACTIVE=0
    if ! package_release_lock; then
        echo "Package output verified, but the publication lock could not be removed: $PACKAGE_LOCK" >&2
        return 1
    fi
}

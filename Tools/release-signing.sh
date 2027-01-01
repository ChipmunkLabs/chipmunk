#!/bin/bash
# Distribution policy only. Sourcing this file performs no system operations.
# A customer release must use independently approved public signer metadata.
release_signing_policy() {
    local identity="$1" team="$2" name="$3" profile="$4"
    if [[ ! "$team" =~ ^[A-Z0-9]{10}$ || -z "$name" || "$name" == *$'\n'* || "$name" == *$'\r'* || -z "$profile" ]]; then
        echo "Distribution requires the approved Developer ID name, 10-character Team ID, and a notarytool profile." >&2
        return 1
    fi
    if [[ "$identity" != "Developer ID Application: $name ($team)" ]]; then
        echo "The signing identity does not exactly match the approved Developer ID Application name and team." >&2
        return 1
    fi
}

# Only inspect public metadata from a staged app, never the user's certificates.
release_signature_metadata() {
    local metadata="$1" identity="$2" team="$3" authority
    authority="$(printf '%s\n' "$metadata" | awk '/^Authority=/{sub(/^Authority=/,""); print; exit}')"
    [[ "$authority" == "$identity" ]] || { echo "Unexpected leaf signing authority." >&2; return 1; }
    printf '%s\n' "$metadata" | grep -Fxq "TeamIdentifier=$team" ||
        { echo "Unexpected signature team." >&2; return 1; }
    printf '%s\n' "$metadata" | grep -Eq '^CodeDirectory .*flags=.*[(]([^)]*,)?runtime(,[^)]*)?[)]' ||
        { echo "Hardened Runtime signature missing." >&2; return 1; }
    if printf '%s\n' "$metadata" | grep -Eq 'flags=.*[(][^)]*adhoc'; then
        echo "Ad-hoc signature is not a customer release." >&2; return 1
    fi
    printf '%s\n' "$metadata" | grep -Eq '^Timestamp=[^[:space:]]' ||
        { echo "Secure timestamp missing." >&2; return 1; }
}

release_verify_signature() {
    local app="$1" identity="$2" team="$3" metadata requirement
    # Require Apple-issued Developer ID Application (leaf OID), not merely
    # matching text on a self-signed certificate. Also pin the actual Team ID.
    [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || return 1
    requirement="=anchor apple generic and identifier \"com.kdh462009.chipmunk\" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\""
    codesign --verify --deep --strict --verbose=2 "$app" || return 1
    codesign --verify --strict -R "$requirement" "$app" || return 1
    metadata="$(codesign -dvvv "$app" 2>&1)" || return 1
    release_signature_metadata "$metadata" "$identity" "$team"
}

release_notary_accepted() {
    local status
    status="$(plutil -extract status raw -o - "$1" 2>/dev/null)" || return 1
    [[ "$status" == Accepted ]] || { echo "Apple notarization was not accepted." >&2; return 1; }
}

release_gatekeeper_metadata() {
    local metadata="$1" identity="$2"
    printf '%s\n' "$metadata" | grep -Fxq 'source=Notarized Developer ID' &&
        printf '%s\n' "$metadata" | grep -Fxq "origin=$identity"
}

release_verify_notarized() {
    local app="$1" identity="$2" team="$3" assessment
    release_verify_signature "$app" "$identity" "$team" || return 1
    xcrun stapler validate "$app" || return 1
    assessment="$(spctl --assess --type execute --verbose=4 "$app" 2>&1)" || { printf '%s\n' "$assessment" >&2; return 1; }
    printf '%s\n' "$assessment"
    release_gatekeeper_metadata "$assessment" "$identity" ||
        { echo "Gatekeeper did not report the approved Notarized Developer ID." >&2; return 1; }
}

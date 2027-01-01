#!/bin/bash
# Synthetic identity metadata only; never invokes codesign, Keychain,
# notarization, account access, builds, packaging or network calls.
set -euo pipefail
cd "$(dirname "$0")/.."
source Tools/release-signing.sh
fixture="$(mktemp -d "${TMPDIR:-/tmp}/Chipmunk-sign-policy.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
team=ABCDEFGHIJ
name='Fixture Owner'
identity="Developer ID Application: $name ($team)"
reject() {
    if "$@" >/dev/null 2>&1; then echo "Expected rejection" >&2; exit 1; fi
}
release_signing_policy "$identity" "$team" "$name" fixture
reject release_signing_policy - "$team" "$name" fixture
reject release_signing_policy "Apple Development: $name ($team)" "$team" "$name" fixture
reject release_signing_policy "$identity" ZZZZZZZZZZ "$name" fixture
reject release_signing_policy "$identity" "$team" 'Other owner' fixture
reject release_signing_policy "$identity" "$team" "$name" ''
reject release_signing_policy "$identity" "$team!" "$name" fixture
echo 'PASS: exact Developer ID name, team, and notary profile required.'
metadata="$(printf '%s\n' "Authority=$identity" 'Authority=Developer ID Certification Authority' "TeamIdentifier=$team" 'CodeDirectory v=20500 size=1200 flags=0x10000(runtime) hashes=20+5 location=embedded' 'Timestamp=Dec 30, 2026 at 8:00:00 PM')"
release_signature_metadata "$metadata" "$identity" "$team"
reject release_signature_metadata "${metadata/Authority=$identity/Authority=Other signer}" "$identity" "$team"
reject release_signature_metadata "${metadata/TeamIdentifier=$team/TeamIdentifier=ZZZZZZZZZZ}" "$identity" "$team"
reject release_signature_metadata "${metadata/(runtime)/(adhoc,runtime)}" "$identity" "$team"
reject release_signature_metadata "${metadata/(runtime)/(none)}" "$identity" "$team"
reject release_signature_metadata "${metadata/Timestamp=/Signed Time=}" "$identity" "$team"
echo 'PASS: mismatched signer/team, ad hoc, absent runtime, or absent timestamp rejected.'
printf '%s\n' '{"status":"Accepted"}' > "$fixture/accepted.json"
printf '%s\n' '{"status":"Invalid"}' > "$fixture/invalid.json"
printf '%s\n' '{"status":"In Progress"}' > "$fixture/progress.json"
release_notary_accepted "$fixture/accepted.json"
reject release_notary_accepted "$fixture/invalid.json"
reject release_notary_accepted "$fixture/progress.json"
reject release_notary_accepted "$fixture/missing.json"
echo 'PASS: only a valid Accepted notarization receipt passes.'
gatekeeper="$(printf '%s\n' 'Chipmunk.app: accepted' 'source=Notarized Developer ID' "origin=$identity")"
release_gatekeeper_metadata "$gatekeeper" "$identity"
reject release_gatekeeper_metadata "${gatekeeper/source=Notarized Developer ID/source=Developer ID}" "$identity"
reject release_gatekeeper_metadata "${gatekeeper/origin=$identity/origin=Other signer}" "$identity"
echo 'PASS: Gatekeeper must report the exact approved notarized origin.'
echo '4 signing policy fixture groups passed.'

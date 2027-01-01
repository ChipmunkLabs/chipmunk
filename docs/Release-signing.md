# Mac distribution and signing

## Two separate paths

Chipmunk's source can be shared without paying Apple. On an Apple silicon
Mac with full Xcode selected, a recipient who trusts and reviews the source
can build the app locally:

```sh
swift test --skip ZZDesignCompareTests
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh
```

The output in `.build/out/v1/` is **local, ad-hoc signed and not notarized**.
It is not a customer release, even when its code signature is internally
valid and the GitHub source revision or SHA-256 checksum is authentic.
A checksum detects changes relative to an expected digest; a GitHub source
revision or provenance establishes a different kind of origin, neither
provides Apple's Developer ID trust or notarization. Mac owners should keep
Gatekeeper enabled. They may independently decide whether to approve an
individual trusted non-notarized app after checking its origin; prefer a
notarized build. Do not bypass or disable system-wide security.

For a normal, Apple-trusted direct-download customer release, the rightful
publisher needs the Apple Developer Program, a valid Developer ID Application
identity (not a development, ad-hoc, self-signed, installer or borrowed
identity), and an authorized notarization account. Apple currently lists
99 USD per membership year (local pricing may vary) and requires an
individual enrollee to have reached the regional age of majority. An
eligible organization must enroll through a person authorized to bind it.
Review [Apple enrollment requirements](https://developer.apple.com/help/account/membership/program-enrollment).
If the owner is not eligible, continue with local/source builds until an
eligible, authorized publisher can lawfully enroll. A credential that belongs
to an unrelated person is not an acceptable shortcut.

## Owner-approved local distribution

Review the exact source revision, dependency lockfile, license notices and
release checklist first. The owner must personally confirm the correct legal
publisher name and Team ID, authorize use of that team's Developer ID, and
set up a notarytool profile with their own credentials according to Apple's
[custom notarization guide](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).
Never paste private keys, certificates with their private keys, or passwords
into chat, source files or a repository issue.

These shell variables are public signer metadata and a local profile name,
not credential values. Replace the examples with the owner's approved values:

```sh
export CHIPMUNK_RELEASE_SIGNER_NAME='Approved publisher name'
export CHIPMUNK_RELEASE_TEAM_ID='ABCDEFGHIJ'
export CODESIGN_IDENTITY="Developer ID Application: $CHIPMUNK_RELEASE_SIGNER_NAME ($CHIPMUNK_RELEASE_TEAM_ID)"
export NOTARYTOOL_PROFILE='owner-approved-profile'
bash Tools/make-app.sh release
bash Tools/verify-distribution.sh .build/out/distribution/1.0.0-100/Chipmunk-1.0.0-100-arm64.zip
```

The release script refuses mismatched names, teams and signing types before
building. It verifies the Apple-anchored Developer ID Application certificate
requirement, app identifier, actual expected team and authority, Hardened
Runtime, and secure timestamp before submission. It requires Apple's Accepted
status, captures the submission log for human review, staples the app,
rearchives the stapled app, validates both staged and extracted app, and
requires Gatekeeper to identify that publisher as notarized. It keeps the
customer archive, SHA-256 and log in the separate distribution directory,
never replacing the local candidate. Check the notary log for warnings even
after acceptance; if submission times out, inspect its ID before retrying.
Follow Apple's
[distribution signing guide](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac),
[notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
and [code signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).

## Optional GitHub Actions release review

A local, uncommitted workflow template is available for owner review. It is not included in this release PR, and no GitHub-hosted runner is authorized. If separately authorized later, the template is manual-dispatch only,
limited to the current protected default branch in a **private repository**.
After making the repository public, this review workflow will refuse to run;
owner-approved local Developer ID signing remains available for public repos.
It requires the typed confirmation `NOTARIZE REVIEW CANDIDATE`, and its
dedicated `macos-release-review` environment must be configured by the owner
before supplying credentials. Add required reviewers, prevent self-approval
where available, forbid bypassing approval, and restrict deployment branches
to the protected default branch. Do not use the workflow if these protections
aren't available. No pull requests, tags, scheduled events or automatic pushes
trigger the workflow.

Environment variables (owner sets after review):

- `CHIPMUNK_RELEASE_ENABLED`: `true` only after the owner has reviewed the
  exact workflow and environment controls.
- `CHIPMUNK_RELEASE_SIGNER_NAME`: exact public Developer ID publisher name.
- `CHIPMUNK_RELEASE_TEAM_ID`: exact public 10-character Team ID.

Environment secrets (owner administers in GitHub, never in a source or chat):

- `MAC_DEVELOPER_ID_P12_BASE64`: authorized Developer ID Application
  PKCS#12 certificate and private key, base64 encoded.
- `MAC_DEVELOPER_ID_P12_PASSWORD`: its export password.
- `MAC_NOTARY_APPLE_ID`: authorized notarization Apple Account.
- `MAC_NOTARY_APP_SPECIFIC_PASSWORD`: app-specific notary password,
  not the account's ordinary password.

Prefer local signing if there is any concern about giving CI access to the
publisher's signing credentials. GitHub-hosted arm64 runners can incur
private-repository usage charges. The workflow uses read-only repository
permissions and fully pinned official actions. Tests execute before secrets
are injected. Signing uses a new temporary Keychain in the dedicated runner;
the raw secret environment values are unset and temporary certificate file
removed before packaging, and the original runner Keychain search list is restored and the temporary
Keychain deleted on exit. Never use
this workflow on an unreviewed source revision or shared/self-hosted runner.
Keep the environment secrets scoped to this workflow's approval process,
audit logs for leakage, and rotate credentials if exposure is suspected.

The only upload is a seven-day private Actions **review artifact**, containing
the notarized ZIP, checksum, Apple submission log and reviewed commit
identifier. It is not a GitHub Release, a public download, or automatic
publication. Verify the log and checksum, use an authorized fresh Mac
without developer signing access to test the downloaded ZIP through normal
Gatekeeper evaluation and startup, then have the owner approve public
distribution separately. Do not publish a failed or incomplete artifact.

Official GitHub references:
[Apple certificate installation](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications),
[secure workflow use](https://docs.github.com/en/actions/reference/security/secure-use),
[protected environments](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments),
[runner specifications](https://docs.github.com/en/actions/reference/runners/github-hosted-runners).

## Qualification status

`bash Tools/test-release-signing.sh` exercises synthetic name, team, signature,
notary response and Gatekeeper metadata cases without accessing Keychain,
Apple or credentials. `bash Tools/test-package-publish.sh` verifies preservation
and rollback of prior package sets. A real Developer ID certificate, notary
submission, protected environment and Apple-signed archive have **not** been
exercised here. The workflow is prepared, not enabled, and is not proof of a
notarized release.

### Local checkout input inventory

After a successful frozen Mac candidate build, generate and independently
verify the complete local build-input inventory from the same checkout:

```bash
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
shasum -a 256 -c .build/out/v1/Build-Inputs.sha256
```

The inventory covers visible `Sources` files, the resolved package manifest,
license and Mac packaging scripts. Complete comparison catches added or removed
source files as well as changed digests. This is a reproducible local review
aid, not Apple signing, an attestation of third-party dependencies, or proof
that an externally downloaded archive was built from that checkout. Verify the
ZIP and signatures independently using the release instructions above.

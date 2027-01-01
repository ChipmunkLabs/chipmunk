# Chipmunk 1.0.0 · initial macOS preview

**Your models. Your workspace. Your decisions.**

Chipmunk brings local-first conversations, reviewed coding work, personal
assistants, documents and activity into one native workspace.

## What's included

- **Chat:** sections and projects, saved chats, branches, bookmarks, workspace
  search, reviewed model context and explicit optional cloud routes.
- **Code:** native file navigation and working-copy editing, exact diff approval,
  Guided test and repair workflows, named-test receipts, local Git inspection,
  and interrupted-work recovery.
- **Agents:** persistent Chip and MiniChips, bounded independent Code Subagents,
  and separately reviewed private Python candidate comparisons.
- **Workspace:** searchable settings, custom Desktop Chip and accents, artifacts,
  schedules, menu-bar shortcuts, usage history and reviewed storage cleanup.
- **Device Link:** a separate native iPhone companion source project and
  least-privilege Mac hosting. Physical pairing and signed iPhone installation
  are not yet qualified.

## Installation

This candidate is built for Apple silicon Macs. Its deployment target is macOS
13; individual capabilities have additional OS, hardware and model requirements.
Apple Intelligence is optional, local and subject to device/context limits.
Compatible local server and external account routes require their own setup.

Verify the downloaded ZIP against its matching SHA-256 checksum:

```sh
shasum -a 256 -c Chipmunk-1.0.0-arm64-local.zip.sha256
```

An ad-hoc-signed preview is not Apple Developer ID signed or notarized. If
macOS refuses to launch a verified preview, follow Apple's per-app approval
instructions in the [Mac release guide](Mac-release.md). Keep Gatekeeper
enabled. Do not approve an unexpected or unverified download.

## Preview scope

Use ordinary project checks only with trusted repositories; they retain your
Mac account's permissions. The optional bundled restricted Python worker runs
only explicitly reviewed private fixture copies and cannot establish general
code correctness. Model quality varies, and no model/tool/product superiority
is claimed.

Live external account writes, physical device pairing, old-OS and clean-machine
distribution are separate qualification gates. See the
[release checklist](Release-readiness-checklist.md) and actual
[verification history](../V1_PROGRESS.md).

MIT license. This note is prepared for maintainer review; the pull request
itself does not publish a release.

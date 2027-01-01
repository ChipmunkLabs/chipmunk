# Chipmunk 1.0.0 for macOS

Build 100 is an Apple silicon **local review candidate**. Keep the ZIP
private. The local signature is ad hoc. Distribution still requires a
reviewed source revision, separate signing, notarization and owner approval.

## Install and try the candidate

Build with full Xcode selected on an Apple silicon Mac. Swift Package Manager
resolves [SwiftMath 1.8.1](../Package.resolved) on first build. To recreate
the local package without a signing account, run these commands from the
repository root.

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
```

The build produces `.build/out/v1/Chipmunk.app`, an arm64 ZIP and a
SHA-256 checksum beside it. The verifier checks the archive against that
checksum, verifies the signatures and resources of both the extracted and
published app, and compares complete bundle contents. It checks metadata, arm64 architecture, deployment target, optional framework
linkage, hardened signature, entitlements, icons, fonts and license files.
The optional launch step starts only the extracted app in a temporary
library, checks macOS startup and the app’s storage lease, quits that
process normally and checks cleanup. Use the script only on your own build.

**Try it with disposable data first.**

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode uses a new library and preferences. Normal quit removes
them. An abnormal termination can leave temporary files behind. Temporary
mode is a data separation feature. It does not sandbox the process. Avoid
real account sign-ins, project commands, private notes or saved keys in
a rehearsal.

For regular use quit any other copy, keep the previous app and backup,
then open the new bundle without the argument. If installing in Applications,
copy the entire bundle. Use **Help → Chipmunk Help** and the
[workspace guide](../README.md#workspace) for the controls. Closing all
windows keeps the app available for scheduled tasks. Use **⌘Q** to quit.

## Runtime coverage

| Area | Available in this build | Qualification |
| --- | --- | --- |
| Mac | Native SwiftUI. Minimum deployment target 13.0. Candidate binary is arm64. | Built on macOS 27.3.1 with Xcode 27.3 (27C47) and Swift 6.4.4. Test the oldest supported Mac separately. |
| On device | Apple Intelligence with the system language model available, macOS 26 or later. | Real inference exercised on one M4 Max Mac. No model weights included. |
| Local API | OpenAI-compatible loopback server with model discovery and streaming chat. Presets for oMLX, [Ollama](https://docs.ollama.com/api/openai-compatibility) and [LM Studio](https://lmstudio.ai/docs/developer/openai-compat). | Real inference exercised with a 4-bit Qwen3.5 4B variant on an isolated oMLX server. Ollama and LM Studio still need live runtime checks. No weights are bundled. |
| Cloud and search | Explicit one-request preview for OpenAI, Anthropic, Gemini and Grok API text requests; separate reviewed image input on supported key-based routes. Seven built-in search integrations. | Synthetic transport coverage. Verify account scopes, actual billing, image/model compatibility, consent, cancellation and errors with approved provider test accounts. |
| Native agenda | EventKit Calendar and Reminders: explicitly authorize OS access, review bounded summaries and approve single-item creation. | Mock backend coverage; actual OS authorization, calendar synchronization and live creation require qualification. No edits, deletes or invitations. |
| ChatGPT plan | Optional preview requiring separate account, registration and plan permission. | Eligibility and an actual call remain unverified. Exclude from support claims until [provider requirements](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations) are met. |
| Mac Link | Separate one-item grants and whole-workspace read/control grants over IPv4 loopback or a user-managed private tunnel. | Multiple synthetic clients exercised on the same host, including revocation, exact approvals and duplicate commands. Repeat on physical Macs and iPhone, including disconnect and sleep. |
| Scratchpad | Typed commands, local rewrites and optional push-to-talk. | Selection, interruption, transcript and undo checks use typed or simulated inputs. A real microphone and denied permission paths need a human check. |
| Desktop Chip | Optional desktop companion with clickable activity states. | Native panel and focus checks on one Mac. Verify multiple physical displays, motion preferences and extended energy use. |

This package contains the Mac app. The native [iPhone companion](../Phone/README.md) is built separately and has not been signed or distributed. This package includes no systemwide voice control, paid hosting service, public listener or unattended shell. The earlier web prototype, archived under `Legacy/prototype/`, has its own tests and is not bundled.

## What can leave the Mac

- **Local inference.** The built-in system route uses Apple’s on-device
  model. A loopback model request goes to the configured server. A server
  can itself be a relay. Check its configuration before sending private data.
- **Cloud.** Connecting requests a model list. A send uses the selected
  route and exact previewed content. API credentials remain in memory by
  default; the owner can explicitly remember a verified key in this Mac’s
  nonsynchronizing Keychain and reconnect separately. Optional plan
  registration retains identifiers in preferences. Supported key-based routes
  separately review normalized image input; binaries are not retained in
  chat history. Stopping cannot recall a request the service already received.
- **Plugins.** Read the [service table](../README.md#plugins) before use.
  Sign-in, discovery, searches and PR retrieval contact their respective
  services. The Gmail adapter uses Google’s [single-account MCP endpoint](https://developers.google.com/workspace/gmail/api/guides/configure-mcp-server)
  and [thread summaries](https://developers.google.com/workspace/gmail/api/reference/mcp/tools_list/search_threads).
  Slack uses [user OAuth](https://docs.slack.dev/ai/slack-mcp-server/) and
  public search by default. GitHub uses the signed-in CLI or the
  [read-only MCP endpoint](https://github.com/github/github-mcp-server/blob/main/docs/remote-server.md)
  for issue search and PR diffs. Confirm the destination before granting
  project access. Approved one-shot writes are separate from search access:
  GitHub issue creation and issue/PR comments, Gmail drafts and single-recipient
  sends, Slack nonshared member-channel posts, Linear issue creation and Sentry
  issue comments require the corresponding existing account permissions and an
  explicit reviewed action. These paths have local fixture coverage; provider
  eligibility and live write behavior remain unqualified. Search results and
  model output are untrusted text.
- **Native agenda.** [Calendar and Reminders](User-guide.md#native-calendar-and-reminders)
  requires explicit macOS EventKit permission. Preview selected summaries and
  approve one creation in the exact chosen calendar or list. No existing
  items are edited or deleted and no invitations are created. Calendar
  accounts may synchronize separately; no agenda content is automatically
  sent to a model or persisted as account data by Chipmunk.
- **Peer sharing.** [Mac Link](Mac-Link.md) starts only on request.
  The shared item’s contents and any separately offered diff can be
  read by the permitted device. An SSH tunnel is managed by the owner.
- **Voice.** Recording requires explicit permission and the microphone
  control in Scratchpad. Recognition requires on-device support. A
  local rewrite sends the selected text and instruction to the selected
  local model when requested.
- **Files and commands.** A linked folder can be browsed in Code.
  A watch reads a specific approved local path. Backups include retained
  evidence. Never point a watch at secrets. Approved test commands execute
  repository code as your user. They can access other files or the
  network. Stopping cannot undo side effects. No macOS App Sandbox
  confinement is claimed. Check remote mounts and opened links separately.
- **Storage.** Plaintext chats, drafts, document sources, team history and
  scheduled results can contain sensitive input. The app’s notices and
  activity summaries are for local troubleshooting. Check file and project
  names before sharing any diagnostic.

## Update, restore or roll back

1. Finish active work. Pause important tasks and stop Mac Link. Make a
   [library backup](../README.md#back-up-and-restore-a-library) on a
   private volume. Keep a separate copy of the previous app. Use a
   filesystem backup if you also need settings or nonportable files.
2. Quit Chipmunk. Verify the new app, launch it and check one ordinary
   chat, draft, project assignment, team thread, artifact and paused task.
   A second writer is refused. Existing session files use owner-only
   permissions and older supported schemas migrate on load.
3. To rehearse recovery, restore the backup from **Data & backup** and
   relaunch. Compare saved text and sources, inspect permissions, reconnect
   the desired folders and resume tasks individually. Return to the prior
   library with **Open on launch** and restart. Restoring does not bring
   back keys or peer sessions.
4. To roll back, quit the new app and preserve the current library.
   Open the previous build with a compatible pre-upgrade copy of its data.
   Avoid opening newer data with an older app. Unsupported schemas must
   be kept for a compatible version. Do not merge two session directories.
5. For a storage error, stop editing and keep copies of both the saved
   files and any unsaved text. Check free space, permissions and redirected
   folders. A missing restored library can be returned to its original
   location or switched back to the original library from the recovery
   screen. Recover damaged library preferences from a known good backup.
   Check Activity before retrying interrupted work. Expired approvals
   must be reviewed again.

The default data root is `~/Library/Application Support/Chipmunk`.
The original library uses `sessions`, `Workspace` and `MiniChips`
there. Restored copies use `Libraries/<UUID>/` beneath the same root.
Settings and login references are shared. The portable backup is
unencrypted. Protect it like the full contents of the library.

## Remove the app and local data

- To keep data for later, quit and remove only the app bundle.
- For a full removal, first save anything you want to keep. Disconnect
  plugins and local credentials while their storage volumes are connected.
  Revoke service-side grants separately. Stop Mac Link and close tunnels.
- In **Data & backup**, type `RESET` only for a library you intend to
  erase. Reset clears the active library’s recognized records and shared
  settings. Other libraries, malformed or unrelated files, project folders
  and exports remain. Removing the app alone leaves local data intact.
- Quit before inspecting the data root. Remove only confirmed Chipmunk
  data, restored copies, separate exports, saved credential files and
  backups you intend to discard. Check Keychain for remaining Chipmunk
  entries and macOS permission settings. Keep unrelated files, system
  credentials and your GitHub CLI account intact.

## Repeatable checks

```bash
swift test --skip ZZDesignCompareTests
swift test -c release --skip ZZDesignCompareTests
npm --prefix Legacy/prototype test
git diff --check
```

These commands exclude a separate desktop-capture suite. On a compatible
Mac, prefix the Swift commands with `CHIPMUNK_DEVICE_SMOKE=1` to include
an on-device conversation, follow-up, Chip, two MiniChips, diff review,
scheduled prompt, memo and separate-library restore with disposable data.
To run the same rehearsal against a local server, start a trusted server
with a model you have permission to use. Supply its numeric loopback port
and exact model identifier. Replace the example values with those shown by
your server. This sends synthetic prompts and a small invented diff.

```bash
CHIPMUNK_SERVER_SMOKE=1 CHIPMUNK_SERVER_PORT=8000 \
  CHIPMUNK_SERVER_MODEL='your-local-model-id' \
  swift test --skip ZZDesignCompareTests --filter exerciseRealLocalServerWithDisposableData
```

This check targets `http://127.0.0.1:<port>/v1` only. If authentication is
required, supply a disposable test token through the process environment
as `CHIPMUNK_SERVER_SMOKE_KEY`. Keep credentials out of the command line,
shell history and logs. Quit the temporary server after testing. Chipmunk
does not look up a saved key for this check. With both smoke flags enabled,
the full suite exercises each route independently. The separate live
provider utility is unnecessary.

Use an isolated Mac account with sample data for manual release tests.
Record build, hardware, route, steps, expectation, result and sanitized
evidence. Rehearse the following before distributing.

- [ ] Clean install, update from a prior build, rollback and uninstall on
      the oldest supported OS and a current Apple silicon Mac.
- [ ] Offline launch, restart, draft recovery, Markdown export, low disk
      space and restore from a private backup. Confirm an unavailable
      model leaves a task waiting and no other provider is charged.
- [ ] Pair two Macs, edit a shared memo, interrupt the tunnel, reconnect
      and revoke. Inspect a single edit decision and verify no second write.
- [ ] Use approved test accounts for each advertised plugin and cloud
      provider. Check a private PR against the GitHub diff. Confirm account
      changes and revocation stop searches. Record plan eligibility separately.
- [ ] Keyboard navigation and VoiceOver, Reduce Motion, contrast, speech
      permission denial, focus loss, multiple displays and idle energy.
- [ ] Final dependency and privacy review, product name clearance, release
      notes, signed provenance and human approval for distribution.

Use the [private bug report template](../.github/ISSUE_TEMPLATE/bug_report.md)
for reproducible findings. Never attach API keys, pairing codes, personal
chats or raw backups. For a sensitive report, contact the owner privately.

## Distribution gate

The candidate command deliberately requires ad-hoc signing and an empty
notary profile. A separate approved distribution build uses a Developer ID
Application identity and a notary profile. The release script can submit
to Apple when those are configured. Review Apple’s
[distribution signing](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac)
and [notarization guidance](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
before that step. For an authorized Developer ID release, the script publishes
`.build/out/distribution/1.0.0-100/Chipmunk.app`, the post-staple
`Chipmunk-1.0.0-100-<architecture>.zip`, and its SHA-256 checksum as one
verified, rollback-protected set, separate from local builds. It re-extracts
the final ZIP and checks the signed contents, stapled ticket and Gatekeeper.
See [Mac distribution and signing](Release-signing.md) for the strict publisher/team policy, optional private review workflow, and free source-build alternative.

This distribution path has not been notarized or tested against a signing
account in this pass. Confirm the stapled ticket and Gatekeeper result on
a clean Mac. Keep the resulting checksums with the approved revision,
third-party notices, test record and owner decision. See the
[release-readiness checklist](Release-readiness-checklist.md) for the
publication rollback checks and remaining customer-release gates.

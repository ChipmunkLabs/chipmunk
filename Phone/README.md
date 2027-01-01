# Chipmunk iPhone companion

The native SwiftUI client is a companion to the Mac workspace. The Mac owns the
library, model execution, and mutation receipts. The phone does not run a model
or open a project filesystem directly.

## Read a Mac repair receipt offline

1. In a Mac Guided workflow, select **Save checkpoint… → Minimal JSON**.
   Review the exact text and use **Copy** or **Export file…**. Transfer
   only that text by a method you control.
2. In the companion, tap **Read a Code receipt offline** on the start screen
   or under **Connection → Offline**. Use **Paste** with the complete JSON.
3. Inspect the recorded inputs, write counts, exits and observed test counts.
   **Clear receipt** clears the displayed result. It does not change the
   system clipboard or the original export.

No pairing or model is needed. The viewer holds the parsed result in memory.
It has no host commands or workspace storage. It accepts the ordered v1
Minimal JSON format up to 32 KiB and rejects unrelated fields, inconsistent
counts and unsupported checks. Anyone could write an unsigned receipt. It
cannot establish who produced it or whether the current project still passes.
Keep detailed reports, source text and device invitations out of this viewer.

## Build and test locally

From the repository root:

```sh
# Compile without installing, provisioning or distribution signing.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Substitute an installed simulator's device name and OS if necessary.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

The tests cover stale action targets/revisions, creation permissions, complete
edit bodies, exact complete historical versions, and complete non-empty approval diffs. These tests run in the
simulator and do not verify a physical device or a real private tunnel.
The final local release checkpoint compiled unsigned for generic iOS and
passed 53/53 native iPhone simulator tests (48 contract and 5 visual cases).
This does not verify physical installation, camera, private tunnel, or hardware
Keychain/Data Protection behavior.

## Connect to your Mac

Open Chipmunk's Mac Link workspace device page, start hosting, and invite a
trusted device. Choose only the access the phone needs. Use the private
connection address and port supplied by your own tunnel; Chipmunk does not
configure a tunnel or expose the host service publicly. Compare the displayed
verification code and fingerprint on the two screens before confirming the
device. Keep Chipmunk running on an awake Mac while using the companion.

When a pairing is remembered, the client preserves an unconfirmed mutation
and checks its receipt on reconnect. During a temporary pairing this history
is in memory only: disconnecting or quitting discards it. An action may have
already reached the Mac even if it was not confirmed on the phone; inspect
the Mac before repeating it. The client never automatically repeats the
write. Drafts can be kept on that device when pairing is remembered. An artifact edit must be based on the
complete current body; an approval must show the complete diff. The Mac checks
action access and revision again before applying the mutation. Open Connection
→ Recovery (also available from the unconfirmed-action banner) to see the
last authenticated host response, inspect the precise pending operation and
its text, check its receipt without replaying the operation, or review and
discard local drafts. Dismissing a pending operation does not undo it on the
Mac. Revoke a lost or unused phone from the Mac Link page.

## Diagnose pairing and reachability

Open **Connection setup and diagnostics** from pairing or Connection. This
shows whether a paired host has responded, when the last check happened,
and whether the last known model is ready. A connection check requires an
explicit tap and only reads through an existing pairing. A failed attempt
does not prove the phone's Local Network permission is disabled; check
Settings → Privacy & Security → Local Network if applicable
([Apple local network privacy guide](https://support.apple.com/en-us/102229)).
The built app includes the required local-network usage description
([Apple developer guidance](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)).

The private tunnel must already exist and lead to the Mac's loopback-only
host. Do not open the host to the public internet. Ensure the Mac is awake,
check the invitation/identity and app versions, and review pending receipts
before repeating a command. You can preview and copy a support summary that
contains only app/OS versions, protocol, connection/access categories, times
and an unconfirmed-action indicator. It omits the private endpoint, host and
device names, fingerprint, pairing code, keys, IDs, drafts and workspace
content; nothing is automatically uploaded.

## Inbox and work continuity

Inbox combines unread or failed schedule results, currently running chats and
MiniChips work, explicit code edit reviews offered to this specific phone,
and the phone's local drafts. Filter or search the list, then open the exact
item to inspect it. Navigating does not mark an item read or run an action.
A code edit offered again has a new review identity; an old Inbox item cannot
open or approve a replacement. Approval still requires the current full diff,
control access, and the host's exact revision check. The phone opens the
specific review, displays its expiry countdown and complete exact diff with
line wrapping/copy controls, and disables actions if the offer expires or
its identity changes. It distinguishes truncated review excerpts from full
approval patches and reports hunk counts only for complete unified diffs.
For a well-formed full patch, **Navigate files and hunks** opens exact hunk
headers, old/new line numbers, and the original context/add/remove lines with
previous/next navigation. Malformed, truncated or oversized patches remain
available as exact visible text and do not invent line numbers. The navigator
is read-only; return to the full exact patch for any separately authorized
approval. It closes or withholds content when the review revision/identity
changes or the live grant is unavailable.
Unread results are
explicitly marked read within their detail view.

Offline, Inbox is labeled with last-known status; only bounded item metadata
and local drafts are saved for a remembered pairing, never a live approval
identity or patch. The tab badge is suppressed until the host responds again.
The most recently opened completed items may also be read from an in-memory
cache (up to four items and 2 MB). Cached copies are labeled with their
timestamp and cannot execute host actions; a full authenticated refresh is
required. They are not written to disk, exclude review/approval patches and
unfinished work, and are cleared on disconnect, detected revocation or quit.
You can turn off this temporary cache immediately from Recovery.

Search from the magnifying glass in the connection header. Device only
search reads the synced catalog and the text of already opened, completed
items held temporarily in memory; it does not send the query to the Mac.
Mac + device search adds live matches from the paired host. Results show
their source. A match from opened text can jump to the exact known message,
artifact body or version; if that passage is no longer in the current page,
the companion labels it rather than guessing a new location. If the item
revision changed since the search, a notice identifies the current version as
different even when the original passage uses the same stable block ID. No local
content index or snippets are written to disk.

You can prepare a message or artifact draft while the Mac is offline or busy.
Sending and saving require a current host projection. If an artifact changed,
the comparison sheet shows both the exact Mac version and the local draft.
Keeping a draft updates its base only if those exact reviewed texts and
revision and exact UTF-8 bytes are still current; saving remains a separate
explicit action. **Compare exact versions** on a complete historical artifact
opens the immutable reviewed current/saved pair, with a bounded line diff and
full-text tabs. It distinguishes Unicode byte differences, line endings and
missing final newlines and never guesses a diff for oversized input. The
comparison itself is read-only and grants no restoration rights; any existing
control-authorized restore remains its own exact reviewed confirmation.
No offline action is queued or automatically replayed.

## Code activity and shared Code Subagents reviews

Open **Code** in the companion to track recent local coding activity. Each
receipt represents one original Mac request, separately from an explicitly
offered edit. A pending Mac review does not permit the phone to approve it.
The receipt displays the actual process exit and, where recorded, whether
runner output reported executed tests, no tests, an unconfirmed count, a
build-only process or a non-test compiler/static quality check. An exit of zero without observed tests is not a claim that
unit tests ran. Earlier activity without typed evidence remains unknown.
No command line, raw output, file path or source is transferred through this
receipt, and no action runs a check from the phone.

On Mac, open **Device Link → Host workspace → Share a code review** with a
linked project and local route. Choose the exact Code Subagents report and one
paired device, then review and confirm sharing. **Live progress only** shares
fixed reviewer roles and changing states for this record, not prompts, paths,
source, generated text or model details. **Exact report snapshot** is available
only for a finished or interrupted review; read the full preview carefully,
since it may contain quoted code and partial or unverified model suggestions.
The other paired devices cannot discover or open the grant. Progress does not
automatically become a full report when the review finishes.

A share expires within 15 minutes (or when pairing expires), and the owner can
withdraw it. Changing project/provider, renaming or deleting a shared snapshot,
revoking the device, or stopping hosting requires a fresh explicit share. Code
activity, approval patches and report grants are live-only: losing connection
or sending the app into the background clears those views, and reconnection
requests the exact authorized target again. They are not in the offline
readback cache or saved display identities. Previously viewed or copied text
cannot be recalled. No report share runs a model, edits code, executes a check,
or approves an action. Update both devices to use these live-only shares;
older protocol-v1 companion builds never receive the new receipt/report
identities or report text.

## Review text before sharing

A complete chat message or reply, artifact body or historical version, and
completed scheduled result has **Review export**. Preview the exact selected
text before using the native Share sheet or Copy text. No other message,
hidden history, host metadata or file attachment is added. The system share
sheet lets you choose the destination; Chipmunk never sends it automatically.
On iPhone, the explicit Copy action uses the local clipboard only.

The preview identifies previously viewed offline copies and versions that
changed after selection, without claiming the snapshot is the latest Mac
text. If the current pairing or complete block is no longer available, it
disables export. Review patches, approval requests, partial/truncated/unfinished
messages, failed or incomplete results, device drafts and settings do not
offer complete-text export. Reviewing or copying text does not write to the
Mac or invoke a model.

## Release limits

An unsigned generic build and simulator tests do not qualify a physical-device
release. Development/device signing, actual private-tunnel pairing, interrupted
network/reconnect verification on two physical devices, TestFlight/App Store
review and distribution are separate steps requiring the owner's participation.

### Shared check diagnostics

On the Mac, after a completed recorded project check, open **Device Link → Host workspace → Share check diagnostics**. Choose specific parsed problem rows and a paired device, then review the exact disclosure separately. The phone's **Code → Check diagnostics shared with this device** shows only those historical rows, relative indexed locations and real process evidence; filter by severity or copy one exact row locally. Raw output, original command, unselected rows and unmapped path names are not shared. The share expires within 15 minutes, can be withdrawn, and is revoked on project/session/provider change or another local action. It cannot open files or run checks, is never cached offline, and requires a diagnostics-aware client. The exact observed exit is preserved when a selected test source changed during execution, but this is explicitly unconfirmed rather than a green test result.

### Follow a guided checkpoint

In **Device Link → Host workspace → Share guided coding progress**, choose a saved Guided Coding checkpoint in the original project and a paired device. The exact local review shows which fixed status fields will be disclosed; future append-only recorded steps may update the same grant. On the phone, **Code → Guided checkpoints shared with this device** shows checkpoint phase, recorded dispatch attempts, actual check exits and observed test or non-test evidence. A dispatch attempt is not proof a process is still running; a closed checkpoint is not an overall pass guarantee. Goals, check filters, paths, source digests, output, action/checkpoint IDs and recovery remain on the Mac. No restore, replay or command is authorized. The live-only grant expires within 15 minutes and is revoked on project/provider change, deletion, device revocation or withdrawal. Older clients that lack the dedicated progress capability do not receive it.

### Import an invitation with fewer steps

The Mac still listens only on loopback. If you already have a secure private tunnel, choose **Device Link → Host workspace → Invite device → Show invitation QR…** and enter the numeric private tunnel address and forwarded port that the other device uses. Review and display the one-time QR. On iPhone, choose **Scan or import invitation** and then **Scan invitation QR** (camera permission is requested only on this explicit step), or paste the current invitation text from a trusted source. A valid import only fills editable address/port/code fields; you must still tap Pair and verify matching values before the Mac owner separately approves read or control access. The QR expires with the host invitation and is removed from view on cancellation or scope inactivity. No QR image, secret or route is logged or saved by this flow, and it never creates a tunnel or opens an arbitrary URL. If camera access is unavailable or denied, use the existing manual address, port and one-time code form. Physical camera and real private-tunnel setup require a real-device check.

Expanded static quality receipts include **Rust Clippy** (the actual offline lint process exit, not test execution). Current clients negotiate support for expanded typed runner/quality evidence. Earlier report-capable clients see bounded recorded event labels and a generic failed or unknown outcome instead of unsupported evidence or a false success, and cannot discover a selected diagnostic grant containing an unsupported runner. Diagnostic locations are now mapped exclusively against the check’s captured original index and exact terminal output; unavailable or unmatched locations remain unmapped, never guessed from files appearing in the refreshed project.

### Coding monitor permission

When approving a paired device, the Mac can choose **Coding monitor (read only)**, **Read entire workspace**, or **Control entire workspace**. The coding monitor grants access only to redacted coding activity and exact progress/report/diagnostic shares separately approved for that peer. It does not disclose conversations, project metadata, artifacts, model choices, active raw diffs, or unrelated workspace items; forged requests are denied on the host regardless of the companion UI. No mutations, off-device receipt lookup, drafts/outbox or durable device cache are available to a monitor. Remembering a monitor saves only its encrypted pairing credential. To change permission, revoke it and approve a new invitation. Earlier phones may display the generic read label but remain restricted by the host. An older Mac binary cannot reopen a saved roster containing the new restricted access encoding and accidentally broaden it; use the current version or explicitly forget saved pairings before downgrading.

### Share selected source lines

On the Mac, open a current indexed source file (not a diff) in Code, then **Device Link → Host workspace → Share a source excerpt**. Choose explicit physical line numbers (LF/CRLF/CR, not wrapped display rows), a paired device, and separately review the exact selected source text and line endings. Only that relative path and bounded excerpt (up to 200 lines / 64 KiB) become readable. On the phone, **Code → Source excerpts shared with this device** offers line-numbered read-only viewing, local literal find and explicit local-only copy preserving exact UTF-8 and source terminators. The Mac revalidates the same original indexed source version before each delivery and withdraws on observed drift, project/session/provider change, expiry or revocation. No directory listing, arbitrary path read, execution, editing, replay or offline cache is authorized. Earlier clients must opt into this exact live-only excerpt protocol to discover it.

The Mac Host workspace now groups coding disclosures in a single **Share coding work** center. Expand the specific edit, review, diagnostics, guided checkpoint or source card to review its controls; active share badges show the intended device and expiry. Expand that exact card to withdraw its share. Pairing and local coding tasks are unchanged. The phone’s **Code** library includes **Overview / Shared / Activity** filters and live counts; a shared review’s model progress is not counted as a running local check, and filtering never broadens permissions.

### Prepare a coding follow-up draft

A full-control device can choose **Prepare local chat draft…** on a completed/interrupted redacted coding receipt, select an existing unarchived chat, and write a follow-up question. Review the exact proposed local draft or exact append to existing text before applying it. No automatic send, test run or source change occurs; the opened chat uses the existing send workflow after your own review. Draft text includes only static receipt status, known runner, actual exit/evidence label and your question, not an expiring source/report snapshot, raw output, command, paths, IDs or grants. If the receipt, connection, selected chat or existing draft changed during review, the append is refused. Remembered devices confirm private local persistence before reporting an append succeeded; an unsuccessful write restores the prior draft in memory and reports uncertainty if disk restoration also cannot be confirmed. Temporary pairings keep the draft only in memory until disconnect. Read-only and coding-monitor pairings cannot create these drafts.

Full-workspace companions now show a **Shared** filter in Inbox for currently authorized coding review, diagnostics, guided progress and source excerpts. Live shares are not fake unread results, not running local checks, and never become offline drafts or increase the unread/attention badge. The monitor remains Code-only. Local drafts are limited to supported chat composers and editable artifacts/scratchpad; an unrecognized older cache is left untouched rather than surfacing a secret share as a saved draft. Native simulator visual fixtures render synthetic Code filters, source lines and diagnostic cards at 320-point width and accessibility text sizes; they are not physical-device or private-tunnel validation.

**Selected Git status snapshots.** In Mac Device Link → Share coding work → Git status snapshot, explicitly inspect a bounded local raw Git comparison, choose up to 12 staged/index, working-file or conflict rows (no untracked candidates), optionally include the branch label, then review the exact disclosure to one paired device. The phone shows selected relative labels and status only, never a complete current Git status, source, patch, object ID, absolute root or command. The host validates the same selected observed receipt before authorized deliveries and periodically while live; any observed changed receipt, project/session/provider change, withdrawal, expiry or peer revocation requires a fresh owner review. No Git action, remote arbitrary path read, offline draft/cache or export is authorized; update both devices for the independent capability.

For a local draft based on an earlier exact version, the companion can show a
reviewed proposal for clearly nonoverlapping line-byte changes. Overlapping
or ambiguous changes do not produce a merge proposal. Explicitly retaining a
proposal changes only the local draft and base; saving to the Mac is a separate
normal reviewed action. Nothing is automatically resent.

# Workspace device link (local review)

Chipmunk's Mac owns the saved library, local model, schedule execution and
approval ledger. The new whole-workspace device grant is independent of the
earlier single-chat/document Mac Link. Select the least privilege: Coding
Monitor (redacted coding activity and separately approved exact shares only),
Read entire workspace, or Control entire workspace. Do not grant full access
to a device that should not see the entire workspace.

## Pair

1. On the host: More → Mac Link → Host workspace. Choose a port, name and
   whether to remember approved devices. Start hosting.
2. The listener binds to 127.0.0.1 only. Connect through a private tunnel
   that you already control; Chipmunk does not install or expose one.
3. Invite one device. On another Mac select Join workspace; on iPhone use
   the native client from [Phone](../Phone/README.md). Enter the address
   and one-time code, then compare both the displayed fingerprint and
   verification code. Approve only the access you intend.
4. Keep Chipmunk open and the Mac awake. Stop hosting to disconnect
   devices immediately. Revoke individual devices on the host; saved
   devices require manual host resume after restart and their grants expire.

## Supported local-review workflow

| Area | Read | Control (where available) |
| --- | --- | --- |
| Chats/projects | Search, transcript, project membership | Create, rename, pin/archive, move, select local model, send, stop your own generation |
| Artifacts | Complete current body, source notes and displayed history | Create, rename, edit, pin, restore a complete reviewed version |
| Chip/MiniChips | Conversations and team rooms | Send to local model; Chip mode/model |
| Schedules/inbox | Tasks, results and unread state | Create, pause/resume, run, mark read |
| Code | Redacted activity labels; one expressly offered patch | Approve or decline that exact patch once |
| Reviews/scratchpad/settings/plugins | Active review, scratch document, local model status, plugin status | Pause connected plugins; other sensitive changes remain on Mac |

A device cannot open arbitrary project files, pass a shell command, add an
account or approve a paid cloud request. The Mac validates the grant, exact
displayed revision and typed action before performing it. A remote approval
requires the host owner to offer a pending edit to that exact control device;
withdrawal, expiry, a changed file, a changed project or revoked grant prevents
the action. A large historical revision is an excerpt and cannot be restored
from the client.

Remembered client drafts and pending actions are locally encrypted. If a response
is lost, reconnect to resolve its operation receipt. Do not repeat an uncertain
action until you inspect what the Mac actually saved. An interrupted receipt is
not successful. After revocation, the app clears the device's loaded state on
the next authenticated request.

## Remaining release qualification

Local loopback with synthetic fixtures and the iPhone simulator does not qualify
an actual phone-to-Mac private tunnel, OS permissions, physical installation,
sleep and wake behavior, or third-party accounts. Developer signing,
notarization and App Store distribution are separate owner decisions.

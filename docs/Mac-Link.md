# Continue on another Mac

Mac Link shares one open chat or one artifact from a running host. The host
keeps the library and runs the selected local model. Use two Macs you trust
with the same build of Chipmunk. The host must stay awake. Start with a
sample document and read-only access.

## Pair

1. On the host press **⌘9**, choose **Share from here**, give this Mac a
   recognizable name and select the item. Check the permissions. All
   paired Macs on this share get those permissions. Choose **Create pairing
   code**. Leave the code private. It works once for five minutes.
2. On the second Mac use an existing, authorized SSH connection to forward
   a free local port to the host’s displayed loopback port. The example
   assumes the host showed `51734`, your SSH destination is
   `user@studio.local` and port `18880` is free on the second Mac.

   ```bash
   ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:18880:127.0.0.1:51734 user@studio.local
   ```

   Substitute your own destination and port. Verify the host identity
   before connecting. Keep the tunnel open. This is [local port forwarding](https://man.openbsd.org/ssh.1#L).
   Chipmunk does not enable Remote Login, manage SSH keys or open a router
   port. Avoid public or wildcard listeners.
3. On the second Mac choose **Mac Link → Join another Mac**, enter a device
   name, the local forwarded port (`18880` in this example) and the code.
   Choose **Pair Mac**. Verify the new device name and short ID on the host.
   Cancel an unused invitation. The host accepts up to four devices.
4. End access with **Revoke** beside a specific device, **Stop sharing**
   on the host or **Disconnect** on the client. Stop the SSH command
   separately with Control-C. Revoke lost devices immediately.

## What is shared

| Permission | Data and actions |
| --- | --- |
| Read | The chosen document’s title and current text, or the chosen chat’s saved messages, model label and current streaming excerpt. A new peer can read existing history. |
| Write chat | Send a prompt up to 16 KiB to the host’s pinned local model. This creates messages in that chat. The host can continue to work locally. |
| Write artifact | Edit the shared text up to 256 KiB. The host keeps a version when the content changes. |
| Pause plugins | Separately enabled for this share. See connected plugin names and pause them. Search, credentials and re-enabling are unavailable remotely. |
| One edit decision | A writable chat alone grants no project editing access. On the host, choose a single pending diff and one paired Mac. Confirm sharing the folder name, relative path and full diff. That recipient can accept or decline that specific proposal before its five-minute deadline. |

Remote devices cannot browse the host’s folders, choose a different
project file, submit a replacement patch, approve test commands or use
the host’s cloud credentials. Withdrawing a proposal or revoking the
recipient prevents future approval. Revocation cannot erase previously
seen text or roll back a completed edit. Inspect the file and Activity on
the host if an operation reports an uncertain result.

## Recover a connection

- Keep the original share open. Restore the tunnel using the same forwarded
  port. Refresh before retrying. The client requests newer messages in order
  and retries a pending write with the same change ID.
- If both Macs edited an artifact, choose **View latest** to compare.
  Copy the unsent draft before **Load latest**, then reapply the intended
  parts. Check **History** on the host if a reply was lost.
- A host restart, changing the shared chat or stopping sharing ends the
  live link. Pair again. Unsent client drafts and device secrets are held
  in memory. Reopen the saved item on the host before starting a new share.
- If pairing fails, recheck both ports, the current code and the host’s
  displayed item. Repeated failed connections are temporarily throttled.
  A fresh invitation replaces the old invitation.

## Wire format for version 1

See [MacWire.swift](../Sources/ChipmunkApp/MacWire.swift),
[MacHost.swift](../Sources/ChipmunkApp/MacHost.swift) and
[MacPeer.swift](../Sources/ChipmunkApp/MacPeer.swift). This is an
app-to-app protocol over TCP on IPv4 loopback. The action names look
like paths, but there is no HTTP endpoint. Keep clients on matching
builds during review.

Each connection carries one request and one reply. A four-byte unsigned
big-endian length precedes the frame. A frame contains an ASCII recipient
(`invite` or a device UUID), LF and a [CryptoKit AES-GCM](https://developer.apple.com/documentation/cryptokit/aes/gcm)
combined box containing the JSON payload. The authenticated data includes
the protocol version, direction and recipient. Pairing uses a single-use
128-bit invitation. The authenticated pairing reply supplies a random
256-bit per-device key. Production keys stay in process memory.

| Action | Contract |
| --- | --- |
| `/api/v1/pair` | Request ID becomes the device ID. Receives the initial snapshot and per-device key. |
| `/api/v1/read` | Send a nonnegative cursor. For chats use the last saved message position, starting at zero. Continue while `more` is true. For artifacts use the last revision. |
| `/api/v1/write` | Include `expected`, a unique `change` UUID and `text`. Reuse the change ID only for an identical retry. Stale writes require a fresh snapshot. |
| `/api/v1/edits/decision` | Send the offered ID in `change` plus an `approve` boolean. Inspect the outcome for the same ID. |
| `/api/v1/plugins/pause` | Send the permitted plugin ID. |
| `/api/v1/leave` | End this device’s access. |

Replies echo the request ID. An empty frame denotes failure before a
usable reply. Check errors before consuming a snapshot. Frame limits are
384 KiB per request and 2 MiB per reply, with a ten-second connection
deadline. The host admits up to eight simultaneous connections and pauses
new ones after 24 failed exchanges in 30 seconds. Use the existing Swift
client for interoperability. Never include invitation strings, keys or
payloads in diagnostics.

# Chipmunk

**Development attribution:** Every single Claude Code contributions to Chipmunk are made using my locally hosted AI models. Claude Code is the tool used to work with those models.

Chipmunk is a local-first AI workspace in development. The idea is to run models on your own computer and pick up the same conversation from your other devices.

## Why I started Chipmunk

I downloaded local models and connected them to Claude Desktop on my Mac Studio. I liked the interface and wanted to use the Studio for everyday questions and coding, but my setup felt fragile. From my MacBook, working over SSH meant managing a tunnel and a separate CLI setup. I couldn't reliably pick up the same conversation across the desktop app, terminal, and phone.

Web search was another sticking point. I got a separate search tool working in one chat, but I still had to troubleshoot which tool the app would use when I asked an ordinary question. I started Chipmunk because I wanted my local models and conversations to feel like one workspace, whether I was at my Studio, on my laptop, or away from my desk.

## Building and running the macOS app

Prerequisites: macOS with full Xcode installed. The SwiftUI app and the
Swift Testing suite need Xcode; Command Line Tools alone are not enough
to build the app or run `swift test`. Verified locally with Xcode 27.3 /
Swift 6.4.4 on macOS 27.3 (arm64). Only live chat needs a running
model server. Chipmunk starts without a provider and makes no model
requests until you configure one.

From a clean checkout:

```bash
swift build
swift test
./Tools/make-app.sh
open .build/out/Chipmunk.app
```

`swift test` runs the `ChipmunkCore` unit tests and the `ChipmunkApp`
chat orchestration tests.
`./Tools/make-app.sh` builds a debug `Chipmunk.app` bundle in
`.build/out/`; pass `release` for a release build. Regular chats are
stored as one JSON file per session in
`~/Library/Application Support/Chipmunk/sessions`. New, migrated, and
rewritten sessions use owner-only permissions (`0600` files in a `0700`
directory); existing readable sessions and their directory are tightened
on load, and permission-change failures are surfaced as errors. Older
schema files are migrated atomically on load; files from newer
unsupported schema are refused and left unchanged. If listing sessions
fails, the app keeps the existing sidebar and reports the error in its
status message instead of replacing the list with an empty one.

### Workspace

The sidebar stays visible outside Settings. Use the magnifying glass
or ⌘F to search chats. Expand **More** for **Schedule**. The project
header has a plus button for new projects, and the gear opens Settings.
**Artifacts** collects code blocks from completed replies in the current
conversation. Plugins, Schedule and Code Review are placeholders.

### Chip (prototype)

Choose **Chip** in the sidebar for a temporary conversation with a local
model. After your first message, a smaller Chip stays centered above the
conversation. Chip turns to face the pointer in both places unless macOS
Reduce Motion is on.

Use **Connect a local model** if needed, then click the model at the top right
to choose a model independently of regular chat. Press Return to send.
Chip replies in a message bubble. You can stop a reply and retry it.
Chip only receives this conversation and has no tools or file access.

Chip keeps one conversation in memory, separate from Recents. Use
**… → Clear conversation** to start over. Quitting, disconnecting, changing
the Local API address or using Full Reset also clears the chat and draft.

### Settings

Click the gear or press ⌘, to open Settings across the entire window. Use
**Back to chat**, **Back to Chip** or Escape to return to your conversation.
Choose **Local API** and enter a
base URL such as `http://localhost:1234/v1` and click **Save and connect**.
A bare origin uses `/v1`. An explicit base path is used as entered.
The server must support OpenAI-compatible `GET /models` and streaming
`POST /chat/completions` under that path. Chipmunk accepts loopback addresses on
`localhost`, `127.0.0.1` or `[::1]`. The desktop app starts with no provider
and never imports oMLX credentials.

If the server requires a bearer token, enter it in **API key**. By default
the key stays in memory until you disconnect or quit. Use **Choose save
folder** to save it on a local volume. Chipmunk encrypts the file for that
exact API address and stores the encryption key in macOS Keychain. To change
the save location, re-enter the token and choose another folder. **Forget
key** removes the credential. **Disconnect** forgets both the key and the
address and keeps regular chats.

Once connected, click the model below the prompt. When the server lists
reasoning effort levels for a model, select its effort here and click the
model name to open the model list. Chipmunk keeps choices per model until
you switch providers or quit. It sends the selected value as
`reasoning_effort` on sends and retries. Recognized GPT-OSS IDs use low,
medium and high when the server supplies no levels. Other models without
effort metadata open the model list directly and omit that field.

Sending in an existing chat includes conversation context in the request to
the selected server. Suggestions fill an editable draft without sending.

**Appearance** controls System, Light or Dark mode and the accent theme.
Pick the original logo or one of seven holiday designs. The logo changes
throughout the app and in the Dock. Chip’s sidebar icon keeps the monochrome original.
Chipmunk also updates the Finder icon where the app is writable and has
no other custom icon.

**Auto-switch for holidays** follows the Mac’s local date. It uses
December 20–26, December 31–January 2, October 28–31, Easter Sunday,
the first three days of the Chinese lunar year and of Shawwal (Umm al-Qura),
and [Diwali dates](https://www.drikpanchang.com/festivals/lakshmipuja/festivals-lakshmipuja-timings.html)
through 2048. Local observances may differ. Outside these dates the original
logo appears. Turning the switch off restores the previous manual choice.
Picking a logo turns off automatic changes.

**Data & reset → Full Reset** requires typing `RESET` and confirming. This deletes
local chats, drafts, project groupings, saved API credentials and preferences.
Project files and separate backups are preserved.

### Projects and folders

Create a project with or without a local folder. Click **Local** or
**Remote** above the prompt to change a folder without creating a project.
Linked folders apply to the whole project, or just the current chat in
Recents. For Remote, use **Connect** to open an SMB share in Finder, sign in
there, then choose a connected device and a folder on it. Remote folders
are required. Finder manages the connection and sign-in.

Regular chat history stays in `~/Library/Application Support/Chipmunk/sessions`.
Folder links and project groups are Mac preferences, separate from backups.
Linking a folder does not send its contents to the model. The permission
selector is a preview and does not grant access.

### Backing up and restoring conversations

Quit Chipmunk before copying the session directory so no write is in
flight. `ditto` merges into an existing directory, so the commands below
refuse existing destinations rather than mixing snapshots. Choose a new
timestamped backup path and a fresh move-aside path:

```bash
# Back up (while Chipmunk is closed). Fails if the backup path exists.
set -euo pipefail
SESSIONS="$HOME/Library/Application Support/Chipmunk/sessions"
BACKUP="$HOME/Desktop/Chipmunk-sessions-backup-$(date +%Y%m%d-%H%M%S)"
if [ -e "$BACKUP" ]; then
  echo "Backup destination already exists: $BACKUP" >&2
  exit 1
fi
ditto "$SESSIONS" "$BACKUP"
```

To restore, use the specific backup directory you want; the command
moves any current sessions aside to a new path and fails instead of
overwriting or merging into an existing one:

```bash
# Restore (while Chipmunk is closed). Fails if destinations exist.
set -euo pipefail
SESSIONS="$HOME/Library/Application Support/Chipmunk/sessions"
BACKUP="$HOME/Desktop/Chipmunk-sessions-backup-20261224-120000"
ASIDE="$HOME/Library/Application Support/Chipmunk/sessions.before-restore-$(date +%Y%m%d-%H%M%S)"
if [ ! -d "$BACKUP" ]; then
  echo "Backup directory not found: $BACKUP" >&2
  exit 1
fi
if [ -e "$SESSIONS" ]; then
  if [ -e "$ASIDE" ]; then
    echo "Restore-aside destination already exists: $ASIDE" >&2
    exit 1
  fi
  mv "$SESSIONS" "$ASIDE"
fi
if [ -e "$SESSIONS" ]; then
  echo "Session destination already exists: $SESSIONS" >&2
  exit 1
fi
ditto "$BACKUP" "$SESSIONS"
```

`SessionStore` also provides `backup(to:)` and
`restore(from:to:)` helpers. Backup snapshots every regular session JSON
file byte-for-byte, including hidden, corrupt, identity-mismatched,
invalidly named, and newer-schema files. Restore refuses an existing
destination. Validly named entries are copied byte-for-byte into the
destination, including corrupt, identity-mismatched, and newer-schema
entries, and returned in a `SessionRestoreReport` by category. Invalidly
named JSON files (including hidden files such as `.damaged.json`) are
copied byte-for-byte into a separate sibling
`<destination>.quarantine` directory and listed in
`report.quarantinedFilenames`/`report.quarantineDirectory`, so they remain
available for inspection without entering the active session directory
or blocking healthy sessions. Preserved entries still get rejected by
normal session access when unreadable.

Quarantine publication and destination publication are separate renames,
so the pair is not atomic. If publication stops after the quarantine move
but before the destination move, the complete quarantine is left in
place. Retrying the same restore validates that the existing quarantine
contains exactly the backup's invalidly named files byte-for-byte, leaves
it untouched, and completes the destination publication. An existing
quarantine with different contents is never overwritten or deleted;
restore refuses it and leaves the backup and quarantine intact. An abrupt
stop can also leave an ignored hidden staging directory beside the
destination; a completed destination still causes restore to refuse
rather than overwrite it.

If a write's post-replacement permission check fails, the store rolls
back to the previous contents; if rollback itself fails, it returns
`writeOutcomeUncertain` explaining that the final on-disk state may not
match the error and noting any retained recovery copy. The test suite
exercises these paths with disposable fixture data.

There is no GitHub Actions CI for this repository: verification is done
with the local build, test, and packaging checks above.

The original Stage-0 Node/web prototype is still in the repository
(`package.json`, `src/`, `public/`) and is preserved for reference; it
has not been replaced. Its tests run with `npm test`.

## License

[MIT](LICENSE)

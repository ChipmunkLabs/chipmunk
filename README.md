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
Swift 6.4.4 on macOS 27.3 (arm64). A running oMLX server is only needed
for live chat (default endpoint `http://127.0.0.1:8000`) — it is not
required to build, test, or package the app.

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
`.build/out/`; pass `release` for a release build. Conversations are
stored as one JSON file per session in
`~/Library/Application Support/Chipmunk/sessions`. New, migrated, and
rewritten sessions use owner-only permissions (`0600` files in a `0700`
directory); existing readable sessions and their directory are tightened
on load, and permission-change failures are surfaced as errors. Older
schema files are migrated atomically on load; files from newer
unsupported schema are refused and left unchanged. If listing sessions
fails, the app keeps the existing sidebar and reports the error in its
status message instead of replacing the list with an empty one.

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

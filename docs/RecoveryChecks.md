# Mac recovery checks

Run from the repository root with Xcode selected. These tests use temporary
directories, isolated preferences and synthetic replies. They do not require
provider accounts or a running model server.

```bash
swift test --skip ZZDesignCompareTests --filter 'Schedule.*Tests|Library.*Tests|WorkspaceArchive.*Tests|ReleaseRehearsalTests'
```

## Expected results

| Scenario | Evidence |
| --- | --- |
| The Mac misses multiple runs, including a daylight-saving transition. A model is unavailable. | After a route repair, the original due time survives. Ready tasks run once in queue order. Repeating tasks return to their selected wall time. |
| The app stops during a scheduled run. | Relaunch marks the claim **Interrupted** and unread. A separate pending task remains queued. A manual retry is available from Results. |
| Schedule cannot publish a claim or a finished result. | A failed claim starts no inference. A failed result save keeps the reply in memory, blocks new runs and backup, and allows **Retry** after storage recovers. |
| A workspace file is replaced with a directory or link. | Reading, saving and reset fail without removing the unrelated contents. An oversized write preserves the last private copy. |
| Two windows request a restore, or a restore fails. | Every published copy stays in the library list. A failed install leaves the prior selection and library intact. A successful restore opens separately with paused tasks and no folder grants. |
| A restored subfolder is missing or project preferences cannot be decoded. | Startup stops before loading chats or starting jobs. It does not create an empty replacement. |

## App-private archive transactions

Workspace archives are opened through pinned, no-follow directory descriptors.
A symbolic-link ancestor, linked/nonregular leaf, foreign owner, malformed or
oversized read, or a changed directory/leaf identity refuses the operation.
Controlled macOS system aliases for `/var` and `/tmp` are mapped to their
physical `/private` locations; arbitrary redirected parents are not followed.

Writes use a live advisory writer lease and a private, synchronized staged
file. A new archive is published exclusively; an existing archive is swapped
atomically and the displaced version is retained until exact streamed
SHA-256, inode, directory and lease checks succeed. A rollback is attempted
only while both exact versions remain identifiable. The inverse itself is
verified. Explicit reset quarantines a single exact owned archive before
removing it; an oversized corrupt archive can be reset without reading an
unbounded payload.

If an archive reports an uncertain exchange, stop retrying and inspect the
app-private workspace with other application instances closed. Preserved
`.chipmunk-archive-*.tmp` siblings may hold the displaced or prospective
archive. Chipmunk never automatically deletes an observed unknown replacement
or claims that a failed rollback succeeded. Storage Summary counts nonempty
uncertain sibling bytes; empty advisory `.lock` files are metadata, not saved
chat/source data. Do not blindly remove a live writer lock.

These transactions coordinate cooperating Chipmunk writers and report detected
noncooperating changes. They are not a sandbox or a guarantee against an
arbitrary process running as the same macOS user. Stores with a saved
compare-and-swap stamp also bind exact content and directory/leaf identity;
other stores still own their semantic model-state conflict handling.

The `WorkspaceArchiveTransactionTests` and `WorkspaceArchiveStorageTests`
fixtures use disposable app-private directories to check linked ancestors,
identical-byte inode replacements, exclusive publication, exact rollback,
changed displaced data (including restored timestamps), writer-lock and
directory substitution, lease release during exchange, exact expected previous
stamps, exact returned committed receipts, oversized reset and storage accounting. They do not cut electrical power or alter actual user
workspace files.

## Normal conversation file safety

Normal session JSON reads use an owner-only, singly linked regular file
verified by descriptor and its exact named entry; a linked/nonregular
leaf, redirected ancestor, or record larger than 128 MiB is refused rather
than read or chmodded through a pathname. A legacy migration replaces only
the exact record it decoded. Directory enumeration is bounded and refuses
invalid UTF-8 aliases. A missing active record is distinguished from unsafe
metadata; a damaged record is not silently rewritten.

Normal session writes create a private unique sibling, verify and sync the
approved bytes, then publish by exclusive creation or a checked atomic
exchange. A directory writer lease coordinates separate store actors.
The old inode is retained until the committed bytes and directory are
verified, including an actual rollback check if late permission validation
fails. Interrupted old-style `id.tmp` slots are removed only when their
exact regular bytes remain unchanged after a successful commit. No unknown
entry or directory is overwritten. Explicit deletion similarly quarantines
and verifies the exact owned record before unlink. A failed rollback
reports an uncertain outcome and preserves known recovery siblings.

Full Reset recognizes valid private legacy and new rollback record names,
verifies the stored session identity and exact stable bytes, and does not
remove unrelated JSON or recursively delete an unsafe entry. Normal CRUD
and reset do not automatically restore uncertain replacement bytes. This
is a bounded transaction and cooperation mechanism, not a sandbox from
arbitrary same-user processes. The separate backup/restore and streaming
journal paths retain their own recovery and qualification boundaries.

`SessionRecordSafetyTests` cover disposable ancestor/leaf links, hard links,
folders, oversized sparse records, stale/identical replacements, legacy
migration, exact rollback/deletion, directory writer leases and normal/long
ID private recovery sibling reset. Existing `SessionStoreTests` preserve
legacy interrupted saves, migration, owner-only permissions, collision and
uncertain-write recovery contracts.

### Reviewed session snapshot compare-and-swap

A stale append or rename is refused even when the same message IDs and event
position remain: the session's exact raw content, roles/state, model,
branch metadata and review receipts must still match. Dates compare in the
same canonical persisted millisecond representation, so timestamp-only
changes are stale while sub-millisecond storage noise remains usable.
Mutations use the exact current stored session as their base. A reviewed
branch also rechecks the source file fingerprint at destination publication.
Leased create/append methods are explicitly actor-isolated async entry
points; both a concrete SessionStore and a SessionStoring reference retain
and recheck the cancellation lease immediately before atomic publication.
No stale ID, receipt or canceled setup operation is silently replayed.
Independent session actors take a shared directory read lease, withholding
any record whose writer is still verifying an atomic exchange. Legacy
migration releases that reader before taking the exclusive, exact-prior
write lease; no read-to-write lock upgrade can deadlock. The first verified
sessions directory identity is retained for the actor lifetime; a moved or
replaced directory cannot silently become a new empty active library. A
never-opened missing session deletion is a true no-op/notFound.

### Exact private archive writer ownership

Independently initialized archive values in this app process may observe a
stable committed version of the same app-private filename, but cannot
borrow each other's writer lease or observe a pending exchange. Copies of the same retained archive value share
its local writer capability. A released or replaced lock cannot finalize an
in-flight transaction under a different owner; uncertain recovery siblings
are preserved, never automatically replayed.

## Still requires a Mac rehearsal

Use a disposable macOS account and synthetic data. Follow the
[release guide](Mac-release.md#update-restore-or-roll-back) to restore a
backup. Compare a draft, project assignment, memo source and saved result.
Verify that a paused watch asks for a new file grant. Exercise real sleep
and wake across a due time, and check the queue and Results. Record the app
build, macOS version, route, times and outcome.

The automated checks simulate clock changes and write failures. They do
not exhaust a disk, cut power or verify the durability of macOS preferences
after a crash. If a result is only in memory, copy it somewhere private
before quitting and retry saving when storage is available.

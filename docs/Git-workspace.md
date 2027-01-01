# Local Git workspace

Open a local project in Code, choose **Git history**, then select **Commit history**, **Working changes**, **Branch compare**, or **Offline review**. This is a local repository workflow; it does not fetch, push, commit, switch branches, or automatically ask a model. The history, branch and offline panels are read-only; Working changes separately offers a reviewed index-only unstage.

### First time using Git?

- **Commit:** a saved snapshot in the local repository. **HEAD** is the current checkout's commit. A branch is a named pointer to a commit; a tag names a snapshot. A remote-tracking branch is only your last-known local copy, not current server status.
- **Staged:** what is in Git's staging index for the next commit. **Unstaged:** differences between that index and physical files on disk. An **untracked candidate** is an eligible file not in the index, not a claim of exhaustive Git status.
- **Branch compare:** compares two exact local commits and their unique history; it does not merge them or switch branches.
- **Unstage and undo:** unstaging alters only the reviewed index entries, never the working files. A private saved undo receipt can reverse the exact reviewed index operation if HEAD and index still match. This is not a backup or a general undo button.
- **Offline review:** an unencrypted copy of selected source versions and patch, not a Git stash. Git stash/reflog operations are not currently exposed here; use Git separately for them. A conflict candidate is a textual suggestion only, not a resolved merge.


## Commit history

Choose a locally listed branch/tag snapshot or two exact commit IDs. Inspect changed regular source files or compare a commit with one of its parents. A commit comparison does not silently include uncommitted files. Copy the exact IDs and displayed paths without copying source text. Search the captured local references by branch/tag name or commit ID without refreshing Git. Filtering never changes your selected snapshot or commit; a selected entry outside the search stays visible and labeled.

Check up to 12 committed paths (the same limits and preview as Working changes) or keep one row selected. **Review selected patch…** / **Review checked paths…** displays a combined, deterministic inspection copy with exact path labels and reviewed object IDs before replacing Code Review. All selected blobs are verified again and the previously displayed review destination must still match. A single unsupported line-oriented preview blocks the full bundle; uncheck it or use exact patch export.

**Export exact selected patch…** / **Export checked paths…** creates a verified raw Git-compatible patch or full review checkpoint for the selected committed changes. Target and base object IDs remain pinned even when the physical working file changes.

## Branch compare

Choose two locally listed branch, remote-tracking or tag tips and **Compare local history**. A shared local search filters both pickers while retaining both selected exact snapshots, even if they do not match. The screen uses exact full commit IDs, not branch-name command arguments. It reports the symmetric difference (left-only/right-only commit identity counts), the first 120 unique commits per side, and all best common ancestors up to the supported cap. Remote-tracking refs describe the local snapshot; nothing is fetched. Equal commits, ancestor/descendant relationships, divergent histories, unrelated graphs and criss-cross merges are distinguished. A graph fast-forward relationship is not authorization to change a branch.

Choose **Compare exact tips…**, or select a particular common ancestor and **Base → left…** / **Base → right…** to inspect regular source-file changes in Commit history. This is not a merge preview. When multiple best common ancestors exist, none is silently chosen. Ref tips are rechecked before/after analysis and immediately before opening the file comparison; a moved or no-longer-listed ref requires a refresh. The displayed result is a pinned local snapshot, not live monitoring.

Ancestry refuses shallow repositories, grafted parents, unsupported metadata and bounded command failures rather than making complete-graph claims from partial history. It does not fetch missing objects or invoke hooks, models or plugins. See Git's [merge-base](https://git-scm.com/docs/git-merge-base) and [rev-list](https://git-scm.com/docs/git-rev-list) documentation for the graph definitions.

## Working changes

- **Index:** current committed HEAD tree → local raw index entries. Review what the index holds separately from the working bytes.
- **Working files:** index entries → physical regular UTF-8 files in the authorized project. A missing file is reported only when its absence can be safely established inside the physical project folder.
- **Untracked candidates:** opt in to scan eligible regular paths absent from the current index. The same local Git ignore policy is used for source indexing and these candidates: repository .gitignore rules and pinned .git/info/exclude, with global/system/user exclude files disabled. Candidates are always rechecked before review or export; an unresolved ignore scan never falls back to non-Git discovery. A candidate is still not claimed to be Git's complete porcelain “untracked” status.
- **Conflicts:** inspect exact unmerged index stage objects (merge base, ours and theirs) separately. No conflict is resolved or marked resolved through the review.

For a conflict with base, ours and theirs all present as regular UTF-8 files of the same Git mode, **Analyze three-way text…** performs a separate [git merge-file](https://git-scm.com/docs/git-merge-file) diff3-style simulation using only the three exact index objects in a private disposable repository. It generates the stdout candidate twice, confirms identical bytes/conflict count and unchanged disposable inputs, and exposes each source stage plus exact marked ranges and full candidate. A clean candidate means only that this textual simulation reported no overlapping conflicts; it is not a semantic or repository-specific merge result. Your current working-file edits, custom merge drivers, filters and attributes are not included.

**Recheck and copy candidate** revalidates the complete snapshot and replays the same bounded simulation before copying text. Candidates with unresolved markers are visibly labeled. Nothing is applied, marked resolved, written, staged or executed. Missing/add-delete/type/mode stages, reserved marker prefixes, binary/private/oversized/invalid text remain pairwise inspection only. If you have already edited a manual conflict resolution, the analysis does not overwrite or incorporate it.

The coding source index follows the same local ignore eligibility. A tracked index path remains visible even if a project ignore rule matches it; an untracked or HEAD-only physical file must be currently eligible. Selecting a repository subfolder or unsupported gitfile/linked metadata layout yields an explicit blocked source index instead of an unfiltered fallback. Ordinary non-Git folders remain usable, but nested repository roots are excluded from traversal and can be opened separately. Fresh code-source selections recheck tracked/untracked eligibility and nested boundaries; metadata-only filename typing does not read source or run Git. If the legacy source-index diff's captured HEAD, index or selected working bytes changed, it requires refresh rather than silently showing a newer baseline.

The raw snapshots do not run clean/smudge filters, text-conversion or diff drivers, fsmonitor, hooks, rename detection, checkout, index refresh, or remote fetch. Consequently, status can differ from Git's porcelain output (for example, filtered newline conversion or intent-to-add placeholder entries). Sparse/assume-unchanged working paths are not classified as missing edits. Hidden, private, linked, nested-repository, unsupported and oversized paths are filtered; a partial scan reports why rather than claiming an exhaustive change count. Commit history and working snapshots use bounded local object listings and a pinned repository identity.

Choose a row to inspect exact supported versions. Native line reviews retain exact source byte maps across each selected path and mode header, including CRLF versus LF, bare CR, UTF-8 BOM, canonically equivalent Unicode spellings and escaped control/separator characters. Readable display lines and explicitly labelled byte annotations are not an applicable Git patch; the separate verified raw export preserves the actual patch bytes. Unsupported or oversized reviews are refused rather than fabricated. If the selected path, HEAD, index or repository changed after inspection, refresh rather than silently reviewing newer bytes.

Check up to twelve paths from the same layer and use **Review checked…** to inspect one bounded multi-file patch. Opening it in Code Review is a separate explicit action; a previous review is replaced only after confirmation. No model request is automatic. Conflicts use individual stage comparisons instead of mixing stage pairs in a multi-file review.

## Verified patch export

Use **Export patch…** for the selected row or **Export checked patch…** for checked paths in one normal layer. The exact raw export is separate from the native display-only byte-aware review. It preserves supported CRLF/trailing-newline changes, empty additions/deletions, executable-bit metadata, and quoted Unicode/space path labels.

Before a patch can be saved, Chipmunk creates private disposable local Git worktrees, generates the raw text patch with fixed Git arguments, runs `git apply --check` and actual apply only against a separate disposable matching base, then checks every resulting selected file byte and executable bit. No apply operation targets the real project. A mismatch, stale snapshot, unsupported file/path or exceeded bound refuses the entire export. The preview includes exact patch bytes (the visual renderer may normalize line endings), SHA-256 and selected before/after object IDs. After the save panel, Chipmunk reruns verification and compares the entire output before publishing.

Choose a **new** `.patch` filename. It is saved with private owner-only permissions (0600), never overwriting a pre-existing file or symbolic link. Exported patches contain unencrypted source text. Share only with intended recipients. Verification guarantees the isolated reviewed raw base reproduced the selected content, not that every configured Git repository or future working version will apply it unchanged.

## Reviewed index restore and undo

The **Index actions → Unstage checked changes… (index only)** command deliberately changes only the selected Git index records. It restores their exact reviewed committed object IDs and modes, or removes a newly staged path from the index. Physical source bytes, files, objects, branches, refs, commits and remotes remain untouched. It is not a staging-from-disk command, arbitrary shell tool or model action.

The action has a distinct checked preview with the current/target object IDs and complete index hashes. The owner must explicitly approve a one-use preview within five minutes. The implementation supports only standard checksum-valid, sorted stage-zero **v2** indexes with an optional derived TREE cache. Unsupported formats/extensions, conflict/sparse/split indexes, selected assume-unchanged records and unsafe metadata are declined; use Git externally for those cases. See Git's [index format](https://git-scm.com/docs/gitformat-index) and [update-index documentation](https://git-scm.com/docs/git-update-index).

The operation uses Git's exclusive `index.lock` convention on the pinned `.git` directory, rechecks the exact reviewed bytes and HEAD, and exchanges the new index atomically with the existing index. The displaced index stays at the owned lock until the exchange is checked and synchronized. Cooperating Git writers cannot take the lock. Cancellation or stale validation while both exact exchanged entries are identifiable rolls back before releasing the owned lock. A noncooperating process can still interfere with files on the same Mac; uncertain metadata is retained and reported, not automatically deleted. Chipmunk never removes an existing writer's lock.

Before an approved restore, Chipmunk writes and verifies a private local recovery intent containing the exact previous/resulting index bytes, selected path/object metadata, physical project identity and HEAD. It stores no source text, absolute project path, or reusable approval token. **Undo last reviewed unstage…** reconstructs a new explicit review after reopening the workspace. An interrupted restore is eligible only if its exact resulting index and HEAD are still present with no writer lock. Any intervening index-byte change (including a metadata cache refresh), HEAD change, or repository identity change invalidates undo. The inverse approval is durably consumed before the exchange and cannot be replayed, even after an interruption. One active receipt per project, up to three saved receipts and 32 MiB combined raw index data (48 MiB encoded journal) are supported. A completed undo releases the raw index bytes; explicitly discard older or interrupted metadata only after inspection. Recovery is app-private, not a portable backup. A persistent workspace is required for reviewed index mutations.

If a rare index exchange reports an uncertain outcome, stop further Git mutation and inspect the actual `.git/index` and `.git/index.lock` with other Git processes closed. Do not blindly delete a lock or assume the operation succeeded. The app preserves the uncertain/displaced metadata for local recovery.

## Portable offline review checkpoint

From the verified patch preview, choose **Save full review checkpoint…** to preserve the exact selected before/after source bytes, regular/executable modes, path names, recorded commit/index context, and verified patch. Unlike a patch, a `.chipgitreview` file contains the **complete selected source versions**, including unchanged portions. The file is unencrypted, saved with mode 0600, and never overwrites an existing file. Keep it private; share only when the intended recipients may see both file versions.

Open **Offline review → Open checkpoint…** to independently reconstruct the patch from the saved source versions. Chipmunk validates the canonical envelope SHA-256 and each version digest, generates the patch using local Git, applies only the regenerated patch to a disposable raw tree, and compares every resulting byte/mode. It requires the reproduced patch bytes to match the archived patch exactly. The imported patch is not itself executed; no real repository is linked, accessed, staged or altered. No model or plugin is called automatically.

Read-only replay shows both file versions side by side, mode/byte count/SHA-256, and the exact patch. The saved context is an unverified source claim, not proof of authorship or a server signature. Archive replay fails closed for invalid, modified, oversized, unsupported or non-reproducible files, including a different local Git implementation that outputs different patch hunks. Limits: up to 12 paths, 256 KiB per regular UTF-8 source version, 2 MiB total before/after bytes, 1 MiB patch and 4 MiB canonical archive. Checkpoints are excluded from project indexing.

## Qualification boundary

All mutations in development tests were limited to disposable synthetic repositories. Actual SHA-1 and SHA-256 index restoration, unaffected working files and unrelated stage entries, stale/locked metadata rejection, late cancellation rollback, hostile path-substitution preservation and exact undo were exercised. Raw patch export was tested with Unicode quoted paths, CRLF-only changes, missing trailing newline, empty files, mode changes, exclusive destination and stale source/commit comparisons. Portable checkpoints were independently round-tripped with exact raw modes and bytes and rejected modified envelopes, duplicate/unknown fields, forged digests and traversal, invalid mode, size excess, and linked file destinations. Actual SHA-1 and SHA-256 branch graphs also verified same/ancestor/divergent/unrelated, criss-cross multiple bases, larger bounded side lists and stale/incomplete ancestry refusal while preserving fixture metadata. Three-way simulations verified actual unmerged index stages, manual working-file preservation, clean and marked textual candidates, CRLF/missing newline, Git exit-status saturation at 130 conflict regions, reserved marker/binary/size rejection and stale-stage refusal. Native Git review regressions additionally preserved exact raw BOM/Unicode/CRLF bytes, escaped separators without forged file headers, mode-header line-map offsets, deterministic multi-file byte maps and durable undo preview maps. These are local workflow checks, not proof of universal Git configuration compatibility or competitive coding parity.

## Owner-selected device status observation

The host may grant a read-only historical Git status observation for at most
12 explicitly selected staged, working or conflict rows. The wire receipt
contains only relative paths, status layer/kind, snapshot identity/date,
partial indicator, and an optional branch label when the owner explicitly
selects that label. No source text, object IDs, absolute path, command or
repository capability is disclosed. Untracked candidates cannot be shared
through this status surface.

The host keeps the exact local snapshot and selected rows and revalidates
HEAD, object format, index, working versions, exact label bytes and nested
repository boundary before disclosure. A changed or stale observation must
be revoked or reviewed again, never silently refreshed. This is a read-only
status receipt; it cannot stage, restore, commit, fetch or run Git commands
from a remote device.

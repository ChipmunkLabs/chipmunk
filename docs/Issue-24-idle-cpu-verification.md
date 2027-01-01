# Issue #24 idle-CPU verification

Recorded 2027-01-01 on the verify worktree `verify/issue-24-idle`, cut from
`origin/main` (`e6115ff`). No app code changed; this document is the evidence
that the existing fix holds.

## What was verified

The startup/idle CPU fix from issue #24:

- `ChipMenuVisibility.insertion` in `Sources/ChipmunkApp/ChipmunkApp.swift`
  ignores equal `AppStorage` writes, so an AppKit menu-visibility echo no
  longer re-invalidates observers and re-triggers menu refreshes.
- `WorkspaceCommandCenter.refreshMenus` in `Sources/ChipmunkApp/WorkspaceRoot.swift`
  coalesces menu refreshes through `refreshPending` plus one deferred
  `Task { @MainActor }` `menuRevision` bump, keeping active-window command
  selection synchronous.
- Regression test
  `menuVisibilityEchoesDoNotRewritePreferencesOrOverrideAnUnavailableWindow`
  in `tests/ChipmunkAppTests/WorkspaceNavigationTests.swift`.

## Method

- Debug bundle built with `./Tools/make-app.sh` (exit 0, ad-hoc signed) at
  `.build/out/Chipmunk.app`.
- Only disposable copies launched, each with `--temporary-library`. The
  personal library and other running app processes were never inspected,
  changed, or quit; every launched PID was terminated and confirmed gone.
- Idle CPU measured as cumulative process CPU time
  (`ps -p PID -o time=`) deltas across the idle window, with periodic
  `ps -o %cpu=` samples for context.

## Idle CPU results

The issue reported a fresh process above 90% of a CPU core for over a minute
at idle. After the fix:

| Run | Window | Average CPU |
| --- | --- | --- |
| Single disposable instance | 75 s | 0.03% (0:00.57 → 0:00.59) |
| Independent cross-check instance | 60 s | 0.033% (0:00.55 → 0:00.57) |
| Second instance, first still open | 75 s | 0.51% (startup-burst decay; periodic samples 2.9/0.0/0.2/0.0/0.0) |
| First instance during that window | 75 s | 0.05% |

## Responsiveness

Direct osascript/System Events accessibility reads were blocked by missing
assistive access (`-1728`), so responsiveness was proven two other ways:

- `sample` stacks show the main thread parked in the run loop, not spinning:
  1741/1741 and 2543/2544 main-thread samples in
  `__CFRunLoopServiceMachPort → mach_msg2_trap`, with occasional normal
  SwiftUI render flushes.
- A Quartz `CGWindowListCopyWindowInfo` read found one real rendered
  1904×955 "Chipmunk" welcome window owned by the test PID, and
  `CGWindowListCreateImage` returned a non-blank composited image.

## Tests (actual exit statuses)

- `swift test --filter WorkspaceNavigationTests` — exit 0, 7/7 passed, run
  twice deterministically (~3.5 s each, no retries or flakiness).
- `swift test --filter menuVisibilityEchoesDoNotRewritePreferencesOrOverrideAnUnavailableWindow`
  — exit 0, 1/1 passed.
- `swift test --filter ChipMenuTests` — exit 0 (4 passed, 2 platform-skipped).
- `./Tools/make-app.sh` (debug bundle) — exit 0.

Full discussion with raw evidence:
[issue #24 comment](https://github.com/ChipmunkLabs/chipmunk/issues/24#issuecomment-8289370968).

## Follow-up: window-control interactivity (2027-01-01)

Re-verified while updating PR #39, with two disposable `--temporary-library`
instances open at once (pid 94144 and pid 21185; a second disposable instance,
pid 41143, replaced the first after its window closed). The personal library
was never inspected or changed; every launched PID was terminated and
confirmed gone. Window state was read from the Quartz window list
(`CGWindowListCopyWindowInfo`) and per-window `screencapture` images; input was
synthetic `CGEvent`s posted with `CGEventPostToPid`, also tried through
`cghidEventTap`, `cgSessionEventTap`, `cgAnnotatedSessionEventTap`, cursor
warp, 0.6 s hover and held presses.

Observed interactivity (posted event → observed state change):

- **Open:** each instance's launch produced its `Chipmunk` main window,
  1904×955 at (8,38), in the window list, with a non-blank per-window capture
  showing the welcome screen over the "Temporary" library.
- **Close:** instance 94144 — one Cmd+W while frontmost removed the titled
  window from the list and it stayed gone for over three minutes. On the other
  instance twelve further close attempts (key and mouse paths) did not
  reproduce it, so this rests on a single clean observation.
- **Reopen:** instance 21185 — after a Settings state, one Cmd+W took the
  window out of the list mid-watch and put it back at the default geometry
  1904×955@(8,38) inside a 2.5 s watch. One observation; retries did not
  reproduce it.
- **Menu command:** Settings… (Cmd+,) fired on instance 21185 twice; the
  window content changed (first detection ≤1.3 s and ≤2.4 s at 150 ms poll
  granularity, the first time the window also re-geometried to 1755×835 at
  (131,217)).
- **Not observed:** traffic-light close/zoom clicks, the chip status-item
  popover, dock-icon reopen and the Workspace menu dropdown — about twenty-five
  click attempts across four delivery paths produced no observable effect, and
  the close button never highlighted even under a held press.
- **Controls:** two 2.5 s watches posting only Escape showed no content
  change, so the changes above are attributable to the posted events rather
  than to background activity.

### Independent rerun (Donghui's smoke test, 2027-01-01)

A fresh disposable instance, driven by a real pointer:

- Help > Chipmunk Help opened a separate window; selecting the main Chipmunk
  window in the Window menu and using File > Close removed the main window
  from the Window menu while Help remained — the close path and the scene
  independence working together.
- Workspace > Chip then reopened the main window with the Temporary label and
  the Chip panel selected. That is the `showWorkspace` → `openWindow(id:)`
  fallback plus the pending/`resumeNavigation` flow verified end-to-end with
  real input.
- Normal Quit terminated the test process.

### Distinctions kept in the record

- The chip status-item popover itself was never directly tested: neither the
  smoke test's control interface nor the synthetic mouse harness exposed it.
  Its "Open Chipmunk" routing is code-verified only — `go(_:)` calls the same
  `commands.showWorkspace(...)` the Workspace menu button calls, because
  `navigationOverride` is declared but never assigned anywhere in `Sources/`.
- Dock reopening (Dock click, `open -a`, the reopen Apple event) is a separate
  unresolved bug, tracked as [issue #42](https://github.com/ChipmunkLabs/chipmunk/issues/42).
  It is distinct from the synthetic-harness limitation below: no
  `NSApplicationDelegate`/`applicationShouldHandleReopen` exists in `Sources/`,
  so the id-tagged `WindowGroup` has no reopen target at all.

Limitation, reported rather than claimed as a pass: the test driver stayed
untrusted for accessibility (`AXIsProcessTrusted()=false`; the prompt was
raised once and not granted during the session), synthetic mouse events never
hit-tested against the app, and the user's actively used apps took key-window
status within about a second, so some key commands landed on some attempts and
not others. In the synthetic runs, reopen through the dock icon, the reopen
Apple event, `open -a`, reactivation and a Workspace menu command did not
recreate instance 94144's window — the menu path later proved working under
real input (above), while the dock path remains bug #42. The mouse-delivery
gaps are accessibility limits of the synthetic harness, not observed app
misbehavior: with a real pointer the same controls respond.

This follow-up changes nothing about the original evidence above, which stays
the indirect half of the story: idle CPU of ≈0% of a core, main-thread stacks
parked in the run loop, and non-blank composited window captures.

Regression re-run in this pass (actual exit statuses):
`swift test --filter WorkspaceNavigationTests` — exit 0, 7/7 passed (3.562 s);
`swift test --filter ChipMenuTests` — exit 0, 6/6 passed (0.018 s);
`swift test --filter
menuVisibilityEchoesDoNotRewritePreferencesOrOverrideAnUnavailableWindow` —
exit 0, 1/1 passed (0.001 s).

## Mergeability check (2027-01-01)

`origin/main` had moved to `bf5cf62` (PR #40) while this PR was open. The
branch's merge base is `e6115ff`; the branch adds only this document while main
changed only `docs/Legacy-cleanup-plan.md` in between, so `git merge-tree`
reports no conflict markers and `gh pr view 39` reports `mergeable=MERGEABLE`,
`mergeStateStatus=CLEAN`. Merging main into the feature branch was therefore
not needed; no force-push and no merge of main were performed.

## Conclusion

The welcome screen settles at ≈0% of a core at idle, stays interactive, and
behaves the same with a second instance open. The fix passes verification;
no code commit was needed.
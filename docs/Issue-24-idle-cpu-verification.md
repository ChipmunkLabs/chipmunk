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

## Conclusion

The welcome screen settles at ≈0% of a core at idle, stays interactive, and
behaves the same with a second instance open. The fix passes verification;
no code commit was needed.
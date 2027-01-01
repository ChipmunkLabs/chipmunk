# Coding · real-task workflow

Chipmunk's Code workspace is a local, approval-first coding environment.
Use a trusted project checkout on a feature branch. A model proposal is
not a successful edit, and a verified edit is not a passing test.

## Start a task

1. Open **More → Code** and choose the project folder. Browse/search indexed
   files; use **Code Review** for a read-only local or GitHub diff.
2. Select **Guided coding task**. State a concrete goal, select the relevant
   existing text files and choose the supported test runner (optionally a
   restricted test-name filter). Inspect the exact test command and working
   directory, then approve the baseline run. A failing exit is evidence,
   not an instruction from the test output.
3. Supply and review replacement text, or ask the selected local model to
   propose replacements for the exact selected snapshots and baseline
   output. Model text cannot select additional files or run commands.
4. Read every diff. Confirm only when the proposed change is correct.
   Chipmunk reads the original file version again before writing each file.
   Review-based edits can be applied individually or as a two-to-five-file
   sequential batch with bounded source/output size.
5. Approve the exact verification command separately. Inspect the real exit
   status and captured output. If tests still fail, use **Problems** to
   navigate a recognized diagnostic to the currently indexed file and line.
   Raw output remains visible; unresolved paths never navigate outside the
   indexed project. The Problems shortcut is Command-Shift-P in Code.
   For a failed verification, choose **Revise after failed verification**
   to begin another round with the actual failed check and fresh source
   snapshots. Up to three repair rounds are available per guided task.
   Every model attempt, diff approval and test rerun requires explicit
   owner action; no automatic loop or approval replay.
6. Use **New file…** for a single new supported text/source path under an
   existing project directory. The exact relative path and contents are
   reviewed, existing paths are never overwritten, and successful creation
   requires readback. Directory creation and delete are not supported by
   this workflow.
7. Check **Recovery…** for persisted multi-file operation status and saved
   exact snapshots. If every written file still matches the recorded
   version, review the reverse diff and confirm undo. If there are
   competing changes or a crash before a verified checkpoint, inspect
   the affected files and recover manually; never blindly replay the
   batch or a pending approval.

## Practice from a fresh window

1. Open **Code** (⌘6), choose **Create practice project…** and pick **Count pages**
   or **Limit a value**. Choose a parent folder or **Review in temporary folder**.
   Check the destination, open each of the three files and review its exact bytes.
   **Create & open once** creates a new directory. Keep your own copy if you need
   the project after macOS cleans its temporary directory.
2. **Review guided repair** preselects the editable module, the protected test
   and a named Python check. Review the complete goal, sources, directory and
   command. Baseline and verification use an installed Python runner with your
   Mac account’s permissions. Only run project code you trust.
3. Approve the baseline. Compare the observed error with the expected behavior.
   Edit locally or review a local model request. **Review diffs** becomes available
   when a proposed replacement changes the source.
4. Inspect every changed line. In a package with restricted Python, **Test a copy…**
   is available for a single eligible Python edit with one protected unittest
   file. Select a method, review both copied files and approve one run. Switching
   methods clears both file reviews. The worker can only report that method on
   the copies. A later success on this diff keeps any earlier failure visible.
   See [runtime limits](Isolated-Python.md).
5. Apply only a diff you trust. A successful read-back confirms a write. Approve
   the project check again to verify the result. Compare before and after,
   inspect the actual output and expand the applied diff.
6. **Save checkpoint…** offers a minimal historical receipt or a detailed local
   report. Only the first belongs in the [offline phone viewer](../Phone/README.md).
   **Inspect this exact edit recovery…** can preview a reverse diff when the saved
   versions still match. Undo requires a fresh approval and makes the earlier
   result historical.

## Apple Python repair

With Apple Intelligence selected, Guided defaults to **Complete files → Use
Apple Python repair** after a failed baseline for one nonempty editable
`.py` file up to 2 KiB without embedded triple backticks. Review the goal,
source and **Failure lines** in **Review exact model request**. Protected
files stay read-only. Their contents are only added as references if you
select them, though test output can itself contain lines of test code.

Approve **Suggest replacements once** to request one complete Python code
block. The on-device request uses greedy sampling, up to 800 response tokens,
30 seconds and 8 KiB of output. Lower configured limits still apply.

If the first proposal breaks a rule, choose **Discard suggestion and
review another approach** before applying it. This is available once for
an untouched Apple suggestion at the baseline stage. It restores the
original in the editor and shows revised instructions. The discarded
response stays out of the next prompt. A malformed initial code block also
leaves the original intact and can offer revised instructions. In either
case, sending requires a fresh review and approval.

Check the diff for changes to behavior, then approve the edit and the test
run separately. A failed verification can inform a fresh, manually
approved revision. You can switch to **Targeted edits** to limit the
scope further or turn off Apple Python repair to use the regular
complete-file format.

## Supported check runners

| Runner | Default approved command | Scope |
| --- | --- | --- |
| Swift | `swift test` | Named filter supported |
| Python | `python3 -m unittest discover` | Catalog-selected file/class/method uses an exact bundled harness; manual name filters remain broad |
| Node | `npm test` | Project-defined test script; no arbitrary arguments |
| Rust | `cargo test` | Named filter supported when installed |
| Go | `go test ./...` | Named filter supported when installed |
| Gradle / Java | `gradlew --offline --no-daemon test` (or installed Gradle) | Named filter supported with compatible local JDK and cached dependencies |
| Maven / Java | `mvnw --offline --batch-mode test` (or installed Maven) | Test-class name filter supported with compatible local JDK and cached dependencies |

For ordinary trusted Python catalog checks, the app uses a fixed, digest-pinned
harness to load the exact reviewed relative file and direct synchronous
`unittest.TestCase` method. Only a typed single-test receipt matching its
file, class, method, source version and exit result can confirm execution.
This requires compatible Python 3.9+ and locally available dependencies;
tests requiring package-relative loaders, asynchronous methods, or
unconventional discovery may need the manual project check instead. The
command review shows a compact harness identity, not a pasteable shell command.
Normal project tests are not sandboxed. Separately, the optional
[isolated Python worker](Isolated-Python.md) copies chosen sources and uses
the same fixed harness without changing the original project.

For Java, the selected project must contain a supported build manifest;
install a compatible JDK and local runner or provide an executable supported
`gradlew`/`mvnw` script. The review includes the exact command, project,
and wrapper text. Chipmunk rejects changed wrapper versions, unsupported
interpreters, and wrapper files larger than 64 KB; it executes the reviewed
script bytes with fixed arguments and the original project directory.
Named filters accept letters, numbers and underscores only (Maven matches
the test-class pattern). The offline flags request cached dependencies, but
wrapper setup and project code may still access the network. The JDK
discovery process does not guarantee compatibility with every project.

A missing executable or a nonzero exit is not a successful run. Tests
execute project code as the current Mac user. Only run trusted project code.
The command runner does not inherit shell/API-token environment variables
or accept arbitrary shell strings from the model; it is **not an OS sandbox**.
Timeout, output-limit, cancellation and lingering subprocess output are
reported distinctly. Chipmunk spawns an isolated process group and stops it
where safely identifiable; code that deliberately moves into a separate
group cannot be guaranteed terminated.

The durable edit journal recovers recorded file edits and exact-version
undo after interruption, not the whole guided task. Its view state, proposals,
check context and pending reviews are not automatically restored as a job.
After app termination, reopen the project, inspect Recovery, and start a new
reviewed baseline. Do not replay prior approvals.

## Bounded independent Code Subagents review (qualification pending)

Open **Code → Subagents** to choose 2–6 distinct reviewer roles, a task
brief and up to six reviewed source snapshots (48 KB total). After reviewing
the sources and exact call count, approve a serial review by the currently
selected local model. Each role has an independent context; optional synthesis
uses completed reports with bounded excerpts. Stop the work or save its
attributed report to Artifacts when finished. Subagents cannot invoke tools,
edit files, run checks or write to external services; use the explicit coding
workflow for actual changes and verification. Current implementation awaits
final combined-candidate testing; do not treat it as parallel execution,
automatically resumable orchestration or proof of parity.

## What remains for OpenCode parity

- Qualification on independent Java/Gradle/Maven projects, especially robot
  vendor toolchains. The fixed Gradle/Maven check presets require locally
  installed compatible tools/dependencies. Supported project shell wrappers
  are previewed and checked byte-for-byte; the reviewed script text and
  fixed arguments are executed in the original project directory. Wrapper
  bootstrap/build code may still access the network or other files. This is
  not universal Java support or a sandbox.
- Project-wide agent plans with bounded, repeatable read/propose/review/test
  steps and durable pause/resume after process termination.
- Larger, transactional changes including folder/file lifecycle, richer
  diagnostics and language-server integration, reversible Git actions, safe
  independent worktrees and parallel research.
- Model capability/structured-output support per runtime, reusable commands
  and skills, external-agent/extensions lifecycle and explicit tool policy.
- Clean-checkout and independent-turn real repositories, UI accessibility
  and performance, multi-device and distribution qualification.

Measure the same tasks, hardware, model and budget before claiming parity
or superiority. See [delivery audit and competitive fixtures](ROADMAP-delivery-audit.md).

### Compare independent Python proposals in a private test matrix

From a saved independent candidate report, select **Compare in private test
matrix…**. Choose 2–4 accepted Python alternatives, review one exact original
fixture and every distinct candidate diff, and approve one unchanged named
synchronous unittest. The packaged restricted Python worker runs one original
baseline, then a fresh private copy for each alternative. No ordinary-runner
fallback, model retry, automatic winner, or original source write is allowed.

Inspect the durable actual exits, exact test and source receipts, and any
unconfirmed/unfinished rows. If a worker or original authority changes, later
jobs stop; no work is automatically replayed. A successful row describes that
exact copied fixture and selected test, not the full project or current source
after later edits. Any actual project change still requires separate diff review.

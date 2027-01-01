# Isolated Python checks

Chipmunk can package an optional, separately App Sandbox-restricted XPC worker for explicitly reviewed dependency-free synchronous Python unittest declarations. It copies only selected relative UTF-8 fixture sources, runs one exact class/method in its own disposable worker directory, does not write the original project, and does not use a model or provider account. The bundled runtime is CPython 3.13.18 by [Python Build Standalone](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215), with pinned verified release digests and matching third-party license notices.

The isolated worker has no network or user-selected-file entitlement and is distinct from ordinary project checks. Ordinary local build/test commands retain your normal Mac permissions and must be approved only for trusted code. The isolated worker is currently for synchronous standard-library Python fixtures; it does not provide arbitrary package installs, a shell, arbitrary commands, or isolated Swift/Rust/Node/Java/.NET execution. Time/output and child process limits apply, but isolation is not a proof against intentionally misleading tests or every possible resource-exhaustion attack. No automatic fallback to trusted execution.

## Source builds

The pinned runtime archives are cached under .build/isolated-python-cache and are not committed to the repository. Download them explicitly before packaging:

    python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
    CHIPMUNK_ISOLATED_RUNNER=require ./Tools/make-app.sh release --candidate

The default build uses the verified local cache if present; otherwise it clearly omits this optional worker. A shipped candidate with the runtime bundled requires no separate Python installation. You can disable bundling with CHIPMUNK_ISOLATED_RUNNER=off. No runtime download occurs during app use. ARM and Intel pinned source-build assets are supported by the build script; actual device verification in this checkpoint was on Apple Silicon macOS, not a clean Intel Mac.

Developer-only verification of a local packaged candidate (fixed synthetic fixtures, explicit temporary library, no user project or provider):

    python3 Tools/IsolatedRunner/verify-isolated-worker.py .build/out/v1/Chipmunk.app

The self-check verifies exact test identity, actual failing/passing runs, filesystem/network restriction, child-process refusal, source mutation detection, output cap, cancellation, unsupported coroutine refusal and private cleanup. A successful observed named test is not a claim about the entire original project or a higher-level benchmark result.

The runtime build uses official pinned archives, includes the corresponding licenses and metadata, and verifies each bundled runtime byte through an exact inventory before dispatch. The notices are under the bundled worker's PythonRuntime/licenses directory. Local development signing is ad-hoc; it is not Apple notarization or a universally trusted GitHub download.

## Guided coding evidence

An optional isolated test observation can be prepared from a compatible
Guided task with one exact named Python declaration. The review exposes the
required editable/protected/test sources and selected additional fixtures.
Approval sends only those exact copied paths and bytes to the bundled worker.
The app saves the resulting typed observation separately from ordinary
baseline or repair verification, with a visible current/historical source
status. A saved observation neither applies edits nor authorizes an ordinary
runner, and there is no automatic fallback.

## Check a draft before writing

In **Review edits**, review the exact diff to enable **Test a copy…**.
This separate route requires the packaged worker, a single changed Python
module and one protected test file with an eligible synchronous unittest
method. The sheet shows the proposed replacement and the original tests.
Review both and approve just one method. Only those two files are copied.
Use a fresh review for a different method. Imports of other project modules
may fail because they are absent.

The app checks the session, project, reviewed bytes, plan lifetime, worker
identity, named execution and cleanup. If a check fails, review the draft
again before deciding whether to apply it. A later passing method on the
same proposal keeps the earlier warning. These copy checks are transient.
They do not satisfy the ordinary project suite, create an undo entry, or
appear as project results in the exported receipt.

The packaged diagnostic checks failing and passing proposals against the
same untouched synthetic files. It also verifies durable Code Subagent
candidate and Guided receipts, reopened readback, a normal Unicode copied
fixture and original source preservation.

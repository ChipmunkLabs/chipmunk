<p align="center"><a href="README.md">README</a> · <a href="../../../README.md">English</a> · <a href="../README.md">Index</a></p>

# Contribut to Chipmunk

Thank you say you get interest for Chipmunk — one AI workspace wey dey put
local first for macOS, plus iPhone companion wey dey come. Dis guide go explain
how to set up one local build, run the check of the project, and carry one
change from idea go one merged pull request.

Dem dey develop Chipmunk independently and e macOS app dey available as one
public preview so trusted-project evaluation dey happen, no be one qualified
production release. New contributor should expect one codebase wey dey evolve
for active state, and value small change wey well verify pass big rewrite.

## Ways make you contribut

- **Report one problem wey you fit reproduce** using the
  [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md).
- **Propose one feature or improvement** for one issue wey dey describe the
  motivation, the expected behavior, and how you go verify am.
- **Improve documentation** inside `docs/`, the [user guide](../../../docs/User-guide.md),
  or the [README](../../../README.md).
- **Fix or implement code** for the native app, the shared core, the iPhone
  companion, or the preserved Node/web prototype.

Before you start substantial work, check existing issue make you no create
duplicate, and look the [current scope and remaining qualification](../../../docs/Mac-roadmap-status.md)
and the [progress and verification record](../../../V1_PROGRESS.md) make your
change target the current roadmap no be one area wey don move.

## Wetin you need

The tested development setup for the macOS app na:

- One **Apple silicon Mac** with **full Xcode selected** (the Swift toolchain,
  simulator, and `xcodebuild` dey come from Xcode, no be the Command Line Tools
  alone).
- **macOS 13.0** as the minimum deployment target for the app. Individual
  feature get higher OS, hardware, or connection requirement — for example,
  Apple Intelligence need one eligible Mac for macOS 26 or above.
- **Node.js 20 or newer** make you run or test the original Node/web prototype.
- **Python 3** only for optional tooling, like the isolated-Python runtime fetch
  and the build input manifest script.

Windows and Linux application build no part of the current verified setup. The
shared core (see [Architecture](#architecture-overview)) dey organize am such
that one future shared C++ or Rust core fit sit beside am or replace the
current Swift core without touch the UI.

## Local setup

Clone the organization repository and build from the repository root:

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

Then run the app:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Fresh eligible profile go automatically select Apple free on-device model wen
e dey available, without server, API key, account, or cloud fallback. Make you
start with one disposable library instead of your real one (quit any existing
Chipmunk process first):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode go separate app data; e no be one OS sandbox.

## Command for build, run and test

All command below dey run from the repository root.

### Native macOS app

```bash
# Compile the Swift package and run the unit test. Skipping the design
# comparison fixture match the documented command for the user guide
# and the release guide.
swift build
swift test --skip ZZDesignCompareTests

# The local qualification pass wey dem use before release work.
# Add --help for opt-in native layout and toolchain fixture.
bash Tools/qualify-local.sh

# Build the .app bundle with ad-hoc signing and open am.
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Some streaming case inside `ChatViewModelOrchestrationTests` dey timing-sensitive:
for one verification run of dis guide, dem report "time out waiting" failure
under the default parallel test execution, while the same suite pass all 58 of
e case with `swift test --no-parallel --filter ChatViewModelOrchestrationTests`.
Wen you see one cluster of timeout failure for that suite, re-run am serially
before you treat am as regression.

The optimized release candidate involve additional optional step: fetching the
pinned Python runtime (`python3 Tools/IsolatedRunner/prepare-runtime.py
--fetch`), building with `make-app.sh release --candidate`, and the
`Tools/verify-candidate.sh` check. Dis dey depend on platform and toolchain;
the [README quick start](../../../README.md#quick-start) and the
[Mac release guide](../../../docs/Mac-release.md) document the full sequence.

### iPhone companion (optional)

The companion na separate Xcode project. Compile am unsigned and run e
simulator test:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Substitute the device name and OS of one installed simulator if e need am.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

See [Phone/README.md](../../../Phone/README.md) for detail. Physical
installation, signing, and real-device pairing still na separate
owner-approved step.

### Node/web prototype (optional)

Dem preserve the original prototype and dem still dey test am:

```bash
npm start   # e go run the loopback host (node src/host.js)
npm test    # e go run node --test tests/
```

Testing note for the prototype dey inside the
[user guide](../../../docs/User-guide.md#original-nodeweb-prototype).

### Continuous integration

There no paid CI for dis repository: verification dey run for local, and dem
avoid workflow wey go incur paid GitHub-hosted runner charge. Run the relevant
check for your machine and report which one pass.

## Architecture overview

- **`Sources/ChipmunkCore/`** — platform-independent logic: model, the local
  model catalog, session store, and inference contract. Today e na one SwiftUI
  library target; dem design am such that one shared core (C++ or Rust, still
  one open decision) fit sit beside am or replace am without touch the UI.
- **`Sources/ChipmunkApp/`** — the SwiftUI macOS interface only, plus app
  resource.
- **`tests/ChipmunkCoreTests/`** and **`tests/ChipmunkAppTests/`** — unit test
  for the core logic and view-model orchestration through the real
  `ChatViewModel`, `SessionStoring`, and `OMLXClient`.
- **`Phone/`** — the iPhone companion Xcode project with e own contract and
  visual fixture test inside `Phone/Tests/`.
- **`src/`, `public/`, `tests/*.test.js`** — the original Stage-0 Node/web
  prototype wey dem deliberately preserve. E file and behavior dey inform the
  migration; make you no delete or replace dem without discuss the plan.
- **`Tools/`** — build, signing, qualification, and verification script (shell
  and Python), including `make-app.sh`, `qualify-local.sh`, and
  `verify-candidate.sh`.
- **`docs/`** — guide and record: the [user guide](../../../docs/User-guide.md),
  [release and rollback](../../../docs/Mac-release.md),
  [roadmap status](../../../docs/Mac-roadmap-status.md),
  [isolated Python](../../../docs/Isolated-Python.md), and more.
- **`.github/ISSUE_TEMPLATE/`** — the [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md).

Dem build the package with Swift Package Manager (no be hand-made
`.xcodeproj`) so the app fit build headlessly with `swift build` and
`swift test`.

## Coding convention

- **Small, reviewable change.** One meaningful change per pull request, with
  clear input and acceptance criteria. Commit frequently for the feature branch
  instead of produce one big commit.
- **Keep platform UI separate from shared logic.** New logic wey no depend on
  SwiftUI belong for `ChipmunkCore`; keep `ChipmunkApp` focus on the interface.
- **Match the surrounding style.** Swift file dey use the existing naming and
  organization of dem area; the Node prototype keep e plain ECMAScript module
  style. Commit message na short imperative summary, for example
  "Fix workspace navigation" or "Add the Chip local chat prototype".
- **Add or update test with behavior change.** Core and view-model test dey
  inside `tests/`; the companion get e own test inside `Phone/Tests/`.
  Test through the normal user workflow wen e practical.
- **Keep data outside the repository.** Never commit session transcript,
  personal chat data, secret, model file, or library backup. The runtime
  `/data/` directory, `.build/`, and `node_modules/` na Git-ignored.
- **Sanitize evidence.** For issue and comment, remove name, path, email
  address, account information, credential, pairing code, and private repository
  detail. Use invented text and one disposable project whenever e possible.
- **Report honestly.** Make you no claim say one test, build, or verification
  pass unless e run and e pass; name the check wey you actually run and any wey
  still remain unverified.

## Branch and PR workflow

All change reach `main` through pull request: the **Protect Main** ruleset of
the repository require one PR for every change to the default branch and e
block branch deletion and force push there.

1. **Open or find one issue.** Bug report dey use the
   [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md); feature
   proposal fit be plain issue wey dey describe motivation, expected behavior,
   and verification.
2. **Create one clearly named branch** off `main`, like `local-chat`,
   `session-menu`, or `fix-streaming`. Never work directly on `main`.
3. **Make small, meaningful commit**, inspecting each staged diff and
   running relevant check for local (`swift test`, `npm test`, or the tool
   script wey you touch).
4. **Open one pull request** against `main` wey dey describe the change, the
   verification wey you run, and any remaining limitation. Reference the issue
   with one closing keyword like `Fixes #123` wen the PR fully resolve am; the
   issue close only wen that reference land for the default branch.
5. **Review.** The owner review and merge PR into `main`. Push to one approved
   branch after the first na routine; force push need explicit approval. Keep
   dey respond to review feedback inside the relevant thread.

## Report for security and privacy

Chipmunk keep personal data for local: no credential, transcript, or pairing
code belong for public issue, commit, or test fixture. For possible security or
privacy problem, contact the owner privately (as the
[bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md) suggest)
rather than open one fully public issue with the detail.

## AI contribution

AI tool fit help with development. Wen you contribut with one AI assistant:

- **Verify everything wey the assistant claim.** Run the build, the test, and
  the user workflow, and report actual result for the PR description.
- **Keep change reviewable.** Ask for small piece with clear input and
  acceptance criteria instead of one big generation.
- **Attribution.** Dem acknowledge AI contribution through co-author credit
  only wen the maintainer explicitly request am; contributor should no add
  co-author credit by default. See the [Development attribution](../../../README.md#development-attribution)
  section of the README for the full statement.

## License

Wen you contribut, you agree say dem license your contribution under the
[MIT License](../../../LICENSE), the same license as the project.

## Where to go next

- [README](../../../README.md) — feature, quick start, model choice, and
  privacy.
- [User guide](../../../docs/User-guide.md) — everyday usage, including the
  original prototype.
- [Mac roadmap status](../../../docs/Mac-roadmap-status.md) — current scope and
  remaining qualification.
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — the development and verification
  log.
- [Release notes](../../../docs/Release-notes-1.0.0.md) — the 1.0.0 preview
  scope.

<sub>Dem translate dis document from the English source commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; the English document na e canonical. Dis translation dey still wait native speaker review am.</sub>
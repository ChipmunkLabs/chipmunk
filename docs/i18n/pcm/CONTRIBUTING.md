# How you fit contribute to Chipmunk

<p align="center"><a href="README.md">README</a> · <a href="../../../CONTRIBUTING.md">English</a> · <a href="../../../CONTRIBUTING.ko.md">한국어</a> · <a href="../../../CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="../zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="../es/CONTRIBUTING.md">Español</a> · <a href="../fr/CONTRIBUTING.md">Français</a> · <a href="../de/CONTRIBUTING.md">Deutsch</a> · <a href="../hi/CONTRIBUTING.md">हिन्दी</a> · <a href="../ar/CONTRIBUTING.md">العربية</a> · <a href="../bn/CONTRIBUTING.md">বাংলা</a> · <a href="../pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="../id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="../ur/CONTRIBUTING.md">اردو</a> · <a href="../ru/CONTRIBUTING.md">Русский</a> · <a href="../ja/CONTRIBUTING.md">日本語</a> · <strong>Nigerian Pidgin</strong> · <a href="../ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="../README.md">All languages</a></p>

Thank you as you show interest for Chipmunk — AI workspace wey put local
processing first for macOS, plus iPhone companion wey we still dey develop.
Dis guide show you how to set up local build, run project checks, and carry
your idea reach pull request wey don merge.

Dem dey develop Chipmunk independently. The macOS app dey available as public
preview make owners fit evaluate am with projects wey dem trust. E never be
production release wey pass all qualification checks. If you wan contribute,
bear in mind say the code still dey change. Small changes wey you don verify
well better pass big rewrites.

## Ways you fit contribute

- **Report problem wey you fit reproduce** with the
  [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md).
- **Suggest feature or improvement** for an issue. Explain why you want am,
  how e suppose work, and how you go verify am.
- **Improve documentation** for `docs/`, the [user guide](../../../docs/User-guide.md),
  or the [README](README.md).
- **Fix or add code** for the native app, shared core, iPhone companion,
  or the original Node/web prototype wey dem keep.

Before you start serious work, check existing issues make you no duplicate
work wey another person don do. See the
[current scope and remaining qualification](../../../docs/Mac-roadmap-status.md)
and [progress and verification record](../../../V1_PROGRESS.md) make your
change follow the current roadmap, no be area wey don change since.

## Wetin you need

Na dis development setup dem don test for the macOS app:

- **Apple silicon Mac** wey you don select **full Xcode** for am. Swift
  toolchain, simulator, and `xcodebuild` come from Xcode, no be just Command
  Line Tools.
- **macOS 13.0** na the minimum deployment target for the app. Some features
  need higher OS version, particular hardware or connection. For example,
  Apple Intelligence need eligible Mac wey dey run macOS 26 or newer.
- **Node.js 20 or newer** to run or test the original Node/web prototype.
- **Python 3** only for optional tools, like to fetch the isolated-Python
  runtime and run the build input manifest scripts.

Windows and Linux app builds no dey among the setups wey dem don verify.
Dem arrange the shared core (see [Architecture](#architecture-overview)) so
C++ or Rust shared core for future fit sit beside the current Swift core or
replace am without change the UI.

## Local setup

Clone the organization repository, then build from the repository root:

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

After that, run the app:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

If new profile qualify, e go choose Apple's free on-device model by e self
when the model dey available. E no need server, API key, account or cloud
fallback. To start with temporary library instead of your real one, first
quit any Chipmunk process wey dey run:

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

Temporary mode separate app data; e no be OS sandbox.

## Command for build, run and test

Run all these commands from the repository root.

### Native macOS app

```bash
# Compile the Swift package and run the unit tests. Skipping the design
# comparison fixtures matches the documented commands in the user guide
# and release guide.
swift build
swift test --skip ZZDesignCompareTests

# The local qualification pass used before release work.
# Add --help for opt-in native layout and toolchain fixtures.
bash Tools/qualify-local.sh

# Build the .app bundle with ad-hoc signing and open it.
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Some streaming cases for `ChatViewModelOrchestrationTests` depend on timing.
When dem verify dis guide, dem fail with "time out waiting" under default
parallel testing. But all 58 cases for the same test suite pass with
`swift test --no-parallel --filter ChatViewModelOrchestrationTests`. If you see
plenty timeout failures for that suite, run am again one after another
before you call am regression.

The optimized release candidate get extra optional steps: fetch the pinned
Python runtime (`python3 Tools/IsolatedRunner/prepare-runtime.py
--fetch`), build with `make-app.sh release --candidate`, and run
`Tools/verify-candidate.sh` checks. The steps depend on platform and toolchain.
See the full sequence for [README quick start](README.md#kwik-start) and the
[Mac release guide](../../../docs/Mac-release.md).

### iPhone companion (optional)

The companion na separate Xcode project. Compile am without signing, then run
the simulator tests:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Substitute an installed simulator's device name and OS if necessary.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

See [Phone/README.md](../../../Phone/README.md) for more information.
Installation for physical phone, signing and pairing real devices still need
the owner's approval separately.

### Node/web prototype (optional)

Dem don keep the original prototype for archive under `Legacy/prototype/`, and dem still dey test am for there:

```bash
cd Legacy/prototype
npm start   # runs the loopback host (node src/host.js)
npm test    # runs node --test tests/
```

The notes on how to test the prototype dey for the
[user guide](../../../docs/User-guide.md#original-nodeweb-prototype).

### Continuous integration

No paid CI dey for dis repository. Verification dey run locally; dem avoid
workflows wey go cost money for GitHub-hosted runners. Run the relevant checks
for your machine and report which ones pass.

## Architecture overview

- **`Sources/ChipmunkCore/`** — logic wey no depend on platform: models, the
  local model catalog, session store, and inference contracts. Today na
  SwiftUI library target; dem design am so shared core (C++ or Rust, decision
  still open) fit sit beside am or replace am without change the UI.
- **`Sources/ChipmunkApp/`** — just the SwiftUI macOS interface and app
  resources.
- **`tests/ChipmunkCoreTests/`** and **`tests/ChipmunkAppTests/`** — unit tests
  for the core logic and orchestration of view-models through the real
  `ChatViewModel`, `SessionStoring`, and `OMLXClient`.
- **`Phone/`** — Xcode project for the iPhone companion, with e own contract
  and visual fixture tests for `Phone/Tests/`.
- **`Legacy/prototype/`** (`src/`, `public/`, `tests/*.test.js`, `package.json`) —
  the original Stage-0 Node/web prototype wey dem keep for archive on purpose.
  The files and behavior help guide the migration. No delete or replace them
  without discussion of the plan.
- **`Tools/`** — scripts for build, signing, qualification, and verification
  (shell and Python), including `make-app.sh`, `qualify-local.sh`, and
  `verify-candidate.sh`.
- **`docs/`** — guides and records, including the
  [user guide](../../../docs/User-guide.md),
  [release and rollback](../../../docs/Mac-release.md),
  [roadmap status](../../../docs/Mac-roadmap-status.md), and
  [isolated Python](../../../docs/Isolated-Python.md).
- **`.github/ISSUE_TEMPLATE/`** — the [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md).

Dem build the package with Swift Package Manager, no be `.xcodeproj` wey
dem make by hand. So you fit build the app without open graphical interface,
with `swift build` and `swift test`.

## Coding convention

- **Make small changes wey easy to review.** One meaningful change for each
  pull request, with clear inputs and acceptance criteria. Commit regularly
  for your feature branch instead of making one big commit.
- **Keep platform UI separate from shared logic.** Put new logic wey no
  depend on SwiftUI for `ChipmunkCore`; leave `ChipmunkApp` to handle the
  interface.
- **Follow the style wey dey there already.** Swift files follow the naming
  and organization for their own area; the Node prototype keep e plain
  ECMAScript module style. Make commit messages short, with action first,
  like "Fix workspace navigation" or "Add the Chip local chat prototype".
- **Add or update tests when behavior change.** Core and view-model tests
  dey for `tests/`; the companion get e own tests for `Phone/Tests/`.
  Test through the normal user workflow when you fit.
- **Keep data comot for the repository.** Never commit session transcripts,
  personal chat data, secrets, model files or library backups. Git dey
  ignore the runtime directories `/data/`, `.build/`, and `node_modules/`.
- **Remove private details from evidence.** For issues and comments, remove
  names, paths, email addresses, account information, credentials, pairing
  codes, and private repository details. Use text wey you make up and
  temporary project whenever you fit.
- **Report honestly.** No claim say test, build or verification pass unless
  e actually run and pass. Name the checks wey you run and the ones wey you
  never verify.

## Branch and PR workflow

All changes reach `main` through pull requests. The repository get ruleset
**Protect Main** wey require PR for every change to the default branch and
block branch deletion and force pushes there.

1. **Open or find issue.** Use the
   [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md) to
   report bugs. For feature proposal, normal issue fit describe why you want
   am, how e suppose work, and how you go verify am.
2. **Create branch with clear name** from `main`, like `local-chat`,
   `session-menu`, or `fix-streaming`. No ever work directly for `main`.
3. **Make small, meaningful commits.** Inspect each staged diff and run
   relevant checks locally (`swift test`, `npm test`, or tool scripts wey you
   change).
4. **Open pull request** against `main`. Describe the change, verification
   wey you run, and any limitations wey remain. If the PR solve the issue
   completely, reference am with closing keyword like `Fixes #123`. The
   issue go close only when that reference enter the default branch.
5. **Review.** Na the owner dey review and merge PRs into `main`.
   After first push, normal push to approved branch na routine; force push
   needs explicit approval. Keep answering review feedback for the relevant
   threads.

## Report for security and privacy

Chipmunk keep personal data locally. Credentials, transcripts and pairing
codes no suppose enter public issues, commits or test fixtures. If you see
possible security or privacy issue, contact the owner privately, as the
[bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md) suggest,
instead of sharing the details for public issue.

## AI contribution

AI tools fit help with development. When you contribute with AI assistant:

- **Verify everything wey the assistant claim.** Run build, tests and the
  user workflow, then report the real results for the PR description.
- **Make your changes easy to review.** Ask for small pieces with clear
  inputs and acceptance criteria instead of asking for one big generation.
- **Attribution.** AI contributions get co-author credit only if maintainer
  request am explicitly; contributors no suppose add co-author credit by
  default. See [Development attribution](README.md#who-did-dis-development)
  for the full statement.

## License

As you contribute, you agree say your contributions go dey under the
[MIT License](../../../LICENSE), the same license as the project.

## Where to go next

- [README](README.md) — features, quick start, model choices, and privacy.
- [User guide](../../../docs/User-guide.md) — how to use am every day, plus the
  original prototype.
- [Mac roadmap status](../../../docs/Mac-roadmap-status.md) — current scope
  and qualification checks wey remain.
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — development and verification log.
- [Release notes](../../../docs/Release-notes-1.0.0.md) — scope of 1.0.0 preview.

<sub>Dem translate dis document from the English source commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>. Na the English document be the official source. Dis translation still dey wait for native-speaker review.</sub>

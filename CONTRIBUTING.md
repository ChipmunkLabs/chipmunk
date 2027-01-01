# Contributing to Chipmunk

<p align="center"><a href="README.md">README</a> · <strong>English</strong> · <a href="CONTRIBUTING.ko.md">한국어</a> · <a href="CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="docs/i18n/zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="docs/i18n/es/CONTRIBUTING.md">Español</a> · <a href="docs/i18n/fr/CONTRIBUTING.md">Français</a> · <a href="docs/i18n/de/CONTRIBUTING.md">Deutsch</a> · <a href="docs/i18n/hi/CONTRIBUTING.md">हिन्दी</a> · <a href="docs/i18n/ar/CONTRIBUTING.md">العربية</a> · <a href="docs/i18n/bn/CONTRIBUTING.md">বাংলা</a> · <a href="docs/i18n/pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="docs/i18n/id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="docs/i18n/ur/CONTRIBUTING.md">اردو</a> · <a href="docs/i18n/ru/CONTRIBUTING.md">Русский</a> · <a href="docs/i18n/ja/CONTRIBUTING.md">日本語</a> · <a href="docs/i18n/pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="docs/i18n/ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="docs/i18n/README.md">All languages</a></p>

Thanks for your interest in Chipmunk — a local-first AI workspace for macOS,
with an iPhone companion in development. This guide explains how to set up a
local build, run the project's checks, and take a change from an idea to a
merged pull request.

Chipmunk is independently developed and its macOS app is available as a
public preview for trusted-project evaluation, not a qualified production
release. New contributors should expect a codebase in active evolution and
value small, well-verified changes over large rewrites.

## Ways to contribute

- **Report a reproducible problem** using the
  [bug report template](.github/ISSUE_TEMPLATE/bug_report.md).
- **Propose a feature or improvement** in an issue describing the motivation,
  the expected behavior, and how you would verify it.
- **Improve documentation** in `docs/`, the [user guide](docs/User-guide.md),
  or the [README](README.md).
- **Fix or implement code** in the native app, the shared core, the iPhone
  companion, or the preserved Node/web prototype.

Before starting substantial work, check existing issues to avoid duplicates
and look at the [current scope and remaining qualification](docs/Mac-roadmap-status.md)
and the [progress and verification record](V1_PROGRESS.md) so your change
targets the current roadmap rather than an area that has moved.

## Prerequisites

The tested development setup for the macOS app is:

- An **Apple silicon Mac** with **full Xcode selected** (the Swift toolchain,
  simulator, and `xcodebuild` come from Xcode, not the Command Line Tools
  alone).
- **macOS 13.0** as the app's minimum deployment target. Individual features
  have higher OS, hardware, or connection requirements — for example, Apple
  Intelligence requires an eligible Mac on macOS 26 or later.
- **Node.js 20 or newer** to run or test the original Node/web prototype.
- **Python 3** only for optional tooling, such as the isolated-Python runtime
  fetch and the build input manifest scripts.

Windows and Linux application builds are not part of the current verified
setup. The shared core (see [Architecture](#architecture-overview)) is
organized so a future shared C++ or Rust core can sit beside or replace the
current Swift core without touching the UI.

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

A fresh eligible profile automatically selects Apple's free on-device model
when available, without a server, API key, account, or cloud fallback. To
start with a disposable library instead of your real one (quit any existing
Chipmunk process first):

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

Temporary mode separates app data; it is not an OS sandbox.

## Build, run and test commands

All commands below run from the repository root.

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

Some streaming cases in `ChatViewModelOrchestrationTests` are
timing-sensitive: in a verification run for this guide they reported
"time out waiting" failures under the default parallel test execution,
while the same suite passed all 58 of its cases with
`swift test --no-parallel --filter ChatViewModelOrchestrationTests`. If
you see a cluster of timeout failures in that suite, re-run it serially
before treating them as regressions.

The optimized release candidate involves additional optional steps: fetching
the pinned Python runtime (`python3 Tools/IsolatedRunner/prepare-runtime.py
--fetch`), building with `make-app.sh release --candidate`, and the
`Tools/verify-candidate.sh` checks. These are platform- and toolchain-
dependent; the [README quick start](README.md#quick-start) and the
[Mac release guide](docs/Mac-release.md) document the full sequence.

### iPhone companion (optional)

The companion is a separate Xcode project. Compile it unsigned and run its
simulator tests:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Substitute an installed simulator's device name and OS if necessary.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

See [Phone/README.md](Phone/README.md) for details. Physical installation,
signing, and real-device pairing remain separate owner-approved steps.

### Node/web prototype (optional)

The original prototype is archived under `Legacy/prototype/` and still
tested from there:

```bash
cd Legacy/prototype
npm start   # runs the loopback host (node src/host.js)
npm test    # runs node --test tests/
```

Its runtime session data still uses the repository-root
`data/sessions` store (Git-ignored), so sessions from before the archive
move remain available; a nested `Legacy/prototype/data/` path stays Git-
ignored defensively.

Testing notes for the prototype live in the
[user guide](docs/User-guide.md#original-nodeweb-prototype).

### Continuous integration

There is no paid CI in this repository: verification runs locally, and
workflows that would incur paid GitHub-hosted runner charges are avoided.
Run the relevant checks on your machine and report which ones passed.

## Architecture overview

- **`Sources/ChipmunkCore/`** — platform-independent logic: models, the local
  model catalog, session store, and inference contracts. A SwiftUI library
  target today; designed so a shared core (C++ or Rust, still an open
  decision) can sit beside or replace it without touching the UI.
- **`Sources/ChipmunkApp/`** — the SwiftUI macOS interface only, plus app
  resources.
- **`tests/ChipmunkCoreTests/`** and **`tests/ChipmunkAppTests/`** — unit
  tests for the core logic and view-model orchestration through the real
  `ChatViewModel`, `SessionStoring`, and `OMLXClient`.
- **`Phone/`** — the iPhone companion Xcode project with its own contract
  and visual fixture tests under `Phone/Tests/`.
- **`Legacy/prototype/`** (`src/`, `public/`, `tests/*.test.js`,
  `package.json`) — the original Stage-0 Node/web prototype, archived
  here and preserved deliberately. Its files and behavior inform the
  migration; do not delete or replace them without discussing the plan.
- **`Tools/`** — build, signing, qualification, and verification scripts
  (shell and Python), including `make-app.sh`, `qualify-local.sh`, and
  `verify-candidate.sh`.
- **`docs/`** — guides and records: the [user guide](docs/User-guide.md),
  [release and rollback](docs/Mac-release.md),
  [roadmap status](docs/Mac-roadmap-status.md),
  [isolated Python](docs/Isolated-Python.md), and more.
- **`.github/ISSUE_TEMPLATE/`** — the [bug report template](.github/ISSUE_TEMPLATE/bug_report.md).

The package is built with Swift Package Manager (not a hand-made
`.xcodeproj`) so the app builds headlessly with `swift build` and
`swift test`.

## Coding conventions

- **Small, reviewable changes.** One meaningful change per pull request,
  with clear inputs and acceptance criteria. Commit frequently on the
  feature branch rather than producing one large commit.
- **Keep platform UI separate from shared logic.** New logic that does not
  depend on SwiftUI belongs in `ChipmunkCore`; keep `ChipmunkApp` focused on
  the interface.
- **Match the surrounding style.** Swift files use the existing naming and
  organization of their area; the Node prototype keeps its plain ECMAScript
  module style. Commit messages are short imperative summaries, for example
  "Fix workspace navigation" or "Add the Chip local chat prototype".
- **Add or update tests with behavior changes.** Core and view-model tests
  live under `tests/`; the companion has its own tests under `Phone/Tests/`.
  Test through the normal user workflow when practical.
- **Keep data out of the repository.** Never commit session transcripts,
  personal chat data, secrets, model files, or library backups. The runtime
  `/data/` directory, `.build/`, and `node_modules/` are Git-ignored.
- **Sanitize evidence.** In issues and comments, remove names, paths, email
  addresses, account information, credentials, pairing codes, and private
  repository details. Use invented text and a disposable project whenever
  possible.
- **Report honestly.** Do not claim a test, build, or verification passed
  unless it ran and passed; name the checks you actually ran and any that
  remain unverified.

## Branch and pull request workflow

All changes reach `main` through pull requests: the repository's
**Protect Main** ruleset requires a PR for every change to the default
branch and blocks branch deletion and force pushes there.

1. **Open or find an issue.** Bug reports use the
   [bug report template](.github/ISSUE_TEMPLATE/bug_report.md); feature
   proposals can be plain issues describing motivation, expected behavior,
   and verification.
2. **Create a clearly named branch** off `main`, such as `local-chat`,
   `session-menu`, or `fix-streaming`. Never work directly on `main`.
3. **Make small, meaningful commits**, inspecting each staged diff and
   running relevant checks locally (`swift test`, `npm test`, or the tool
   scripts you touched).
4. **Open a pull request** against `main` describing the change, the
   verification you ran, and any remaining limitations. Reference the issue
   with a closing keyword such as `Fixes #123` when the PR fully resolves
   it; the issue closes only when the reference lands on the default branch.
5. **Review.** The owner reviews and merges PRs into `main`. Pushes to an
   approved branch after the first are routine; force pushes need explicit
   approval. Keep responding to review feedback in the relevant threads.

## Security and privacy reporting

Chipmunk keeps personal data local: no credentials, transcripts, or pairing
codes belong in public issues, commits, or test fixtures. For possible
security or privacy problems, contact the owner privately (as the
[bug report template](.github/ISSUE_TEMPLATE/bug_report.md) suggests) rather
than opening a fully public issue with the details.

## AI contributions

AI tools can help with development. When you contribute with an AI assistant:

- **Verify everything the assistant claims.** Run the build, the tests, and
  the user workflow, and report actual results in the PR description.
- **Keep changes reviewable.** Ask for small pieces with clear inputs and
  acceptance criteria instead of one large generation.
- **Attribution.** AI contributions are acknowledged through co-author
  credit only when the maintainer explicitly requests it; contributors
  should not add co-author credit by default. See the
  [Development attribution](README.md#development-attribution) section of
  the README for the full statement.

## License

By contributing, you agree that your contributions are licensed under the
[MIT License](LICENSE), the same license as the project.

## Where to go next

- [README](README.md) — features, quick start, model choices, and privacy.
- [User guide](docs/User-guide.md) — everyday usage, including the original
  prototype.
- [Mac roadmap status](docs/Mac-roadmap-status.md) — current scope and
  remaining qualification.
- [V1_PROGRESS.md](V1_PROGRESS.md) — the development and verification log.
- [Release notes](docs/Release-notes-1.0.0.md) — the 1.0.0 preview scope.

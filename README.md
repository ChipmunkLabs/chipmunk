<p align="center">
  <img src="Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Chipmunk app icon" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Your models. Your workspace. Your decisions.</strong></p>

<p align="center">A local-first AI workspace for macOS, with an iPhone companion in development.</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#workspace">Features</a> ·
  <a href="#model-choices">Models</a> ·
  <a href="docs/User-guide.md">User guide</a> ·
  <a href="#project-status">Project status</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<p align="center"><strong>English</strong> · <a href="README.ko.md">한국어</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="docs/i18n/zh-TW/README.md">繁體中文</a> · <a href="docs/i18n/es/README.md">Español</a> · <a href="docs/i18n/fr/README.md">Français</a> · <a href="docs/i18n/de/README.md">Deutsch</a> · <a href="docs/i18n/hi/README.md">हिन्दी</a> · <a href="docs/i18n/ar/README.md">العربية</a> · <a href="docs/i18n/bn/README.md">বাংলা</a> · <a href="docs/i18n/pt-BR/README.md">Português (Brasil)</a> · <a href="docs/i18n/id/README.md">Bahasa Indonesia</a> · <a href="docs/i18n/ur/README.md">اردو</a> · <a href="docs/i18n/ru/README.md">Русский</a> · <a href="docs/i18n/ja/README.md">日本語</a> · <a href="docs/i18n/pcm/README.md">Nigerian Pidgin</a> · <a href="docs/i18n/ar-EG/README.md">العربية (مصر)</a> · <a href="docs/i18n/README.md">All languages</a></p>

Chipmunk brings everyday conversations, personal assistants, documents and
approval-first coding together in one native app. Use a model on your Mac,
keep your work organized locally, and continue through a paired device when
your host is available. You choose which files, accounts and operations the
assistant can access.

> **Development status:** macOS 1.0.0 (100) is available as the New Year
> Preview on GitHub for trusted-project, owner-operated evaluation. It is
> not a customer-qualified or notarized production release. The iPhone
> companion has simulator and unsigned-build verification; installation and
> real-device pairing still require qualification.

## Quick start

### macOS

Already have a built Mac app? Open it. A fresh eligible profile automatically
selects Apple’s free on-device model when available, without a server,
API key, account or cloud fallback. If unavailable, Chipmunk explains the
reason and offers explicit local-server setup; browsing chats, artifacts
and project files remains available without a model.

Building from source requires full Xcode selected and an Apple silicon Mac
for the tested local package. The app's minimum macOS deployment target is
13.0; individual features have OS, hardware or connection requirements.

From the repository root:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

To build and verify the optimized local candidate (including the optional separately restricted Python worker):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

The local startup diagnostic opens a disposable profile against a synthetic
loopback stream, including saved history and reported tokens. It does not
query a model or real provider account. Use `bash Tools/qualify-local.sh --help`
for opt-in native layout and local toolchain fixtures.

The pinned Python runtime is fetched by the explicit build step, not at
application use. A bundled candidate does not require installing Python for
isolated checks. The ordinary app can also build without that optional cache.

Start with a disposable library (quit any existing Chipmunk process first):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode separates app data; it is **not** an OS sandbox. The
optional [isolated Python check](docs/Isolated-Python.md) is a separate
App Sandbox-restricted worker, available only in a build that bundles the
verified runtime. It runs one explicitly reviewed synchronous unittest in
a disposable copy. It never writes the original project or falls back to
an ordinary trusted check. Other project runs retain normal Mac permissions.

For installation, rollback and supported systems, read the
[Mac release guide](docs/Mac-release.md). The public preview is provided
as a ZIP with a matching checksum, not a notarized installer.

### Installing a GitHub release

Download the current preview's ZIP and matching SHA-256 checksum from the
[official GitHub Releases page](https://github.com/ChipmunkLabs/chipmunk/releases).
The tested Mac package is Apple silicon (arm64); macOS 13.0 is its deployment
target, not a guarantee that every feature works on that OS.
Apple Intelligence requires an eligible Mac on macOS 26 or later.
Prefer a **Developer ID-signed and Apple-notarized** release.

On a Mac, verify the archive against the checksum from the same release
(for example, in Terminal in Downloads, run `shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`,
replacing the example with the downloaded checksum filename). Do not
install if the values differ. Double-click the verified ZIP to extract it,
then move the entire `Chipmunk.app` bundle to Applications. If replacing an
older build, quit Chipmunk, back up your library, and retain a copy of the
previous app before opening the new one.

A clearly labeled local or community preview may be ad-hoc signed rather than
Apple-notarized. macOS can warn that it cannot verify the developer. A
matching checksum checks the download against the published checksum; it
does not by itself establish trust in its publisher.

Only if you trust the source and have verified the download, try opening the
app, then follow [Apple's per-app approval instructions](https://support.apple.com/en-us/102445)
in **System Settings → Privacy & Security → Open Anyway** if that option is
available. This is optional, not required for notarized builds, and does
not make the app Apple-trusted. Do not disable Gatekeeper or override a
malware warning. If uncertain, build from source or wait for a notarized
release.

Settings → Help & shortcuts includes an optional **Check for updates**
button. It checks the latest public stable release on GitHub only when
you click it, never downloads or executes an update, and does not use
your GitHub credentials. Preview/prerelease versions are not part of this
stable-release check; review the Releases page manually for previews.
Public releases remain separate from local review candidates. Maintainers can use the [release signing guide](docs/Release-signing.md)
for the separate Apple-notarized build and optional protected GitHub workflow.

### iPhone companion

Open [Phone/Chipmunk.xcodeproj](Phone/Chipmunk.xcodeproj) in Xcode. For
simulator tests and an unsigned generic iOS build, follow the
[iPhone companion guide](Phone/README.md). Actual iPhone installation,
signing and private-device pairing remain separate owner-approved steps.

## Workspace

See the [native desktop feature and release review](docs/Desktop-product-research.md)
for design references and synthetic interface previews, and the [integrated product sprint](docs/Sustained-product-sprint.md) for newer native screenshots and verification scope.

| Feature | What you can do |
| --- | --- |
| Chat | Stream replies, choose exact local context, branch from a saved turn, bookmark messages, switch chats with the keyboard, open read-only reference windows, recover drafts and group Projects within Sections. |
| Chip | A personal assistant with chat, coaching, quiz and brainstorm modes. Saved threads stay separate by provider. |
| MiniChips | Work with named teammates in shared rooms or direct messages. Independently review in sequence or explicitly use bounded parallel batches on a compatible local API, then synthesize and save attributable task reports. |
| Code | Search indexed files/symbols, inspect local Git commits and exact diffs, build an explicit reviewed multi-file source plan, recover a guided coding task setup, preview edits and approve named check runs with actual exit and observed test evidence. |
| Code Review | Inspect local and GitHub pull-request diffs, compare revisions, take line-level notes and request a local-model review. |
| Artifacts | Native source/preview split editing, local Find and outline, reviewed selected-text revisions, project/tag filters and related-artifact links, source-backed memos and citation review, checklist progress, bounded Markdown/CSV table editing, version history and text, print-style PDF, portable single-artifact exports, or checked multi-artifact packets. |
| Schedule | Create reviewed personal routines with local sources, time zones and quiet hours, inspect the inbox, optionally pause automatic runs or enable generic macOS result notifications. |
| Activity | Open pending review, task, result and recent local-receipt destinations from one local page, or review a selected digest for copy, Artifact or Chip draft. |
| Device Link | Explicitly pair Mac or iPhone, browse live activity and exact offered diffs, compare drafts, share completed saved text explicitly, and use bounded memory-only cached reads. Coding Monitor, full read-only, and control grants are separate. |
| Menu bar, Scratchpad and Desktop Chip | Open workspace shortcuts, see model state, local usage and redacted outstanding activity, edit selected Scratchpad text, optionally dictate on-device and use a floating companion. |
| Stats | Actual requests, provider-reported input/output tokens when available, per-route usage, rolling 24-hour/7-day totals and an optional app-level request cap with next slot timing. |
| Storage and backups | Measure categorized storage, preview cleanup of eligible older read results or intermediate Artifact versions, and back up or restore a local library. No automatic deletion. |

**Everyday shortcuts:** `⌘N` starts a chat, `⌘F` finds text in the current
conversation, `⌘G` and `⇧⌘G` move between matches, `⌘K` opens commands,
`⌥⌘J` switches chats, and `⌥⌘F` searches the saved local workspace across chats,
artifacts, current-provider Chip conversations, MiniChips rooms and schedule.
Use the file button or `@file` to preview text, locally extracted PDF text or
on-device image OCR before inserting a reference. Only the reviewed text is
inserted; the original document/image is never implicitly uploaded. Supported
key-based cloud routes separately offer exact image preview and one-use upload
review. Binaries are normalized and not retained in chat history.
Use `@` to select reviewed references or teammates
and `/` for actions or prompt templates.
Open **Saved prompts** (bookmark icon) in chat or MiniChips to create and reuse
your own fill-in workflows, preview the filled text and insert it without sending.
In a project chat, the note icon opens a per-project brief; use the context
review button to explicitly include that exact revision in one local reply.
Cloud review has a separate unchecked brief control. Ordinary and linked
sends do not automatically include it.

Choose and reorder optional tools in **Settings → Sidebar** or
**More → Customize sidebar**. The normal More menu contains only hidden tools
and the customization action.

Open Settings with `⌘,`. **General** saves your preferred send shortcut,
optional default reply instructions, text size, reading width, launch behavior and live reply following.
**Local models** includes an explicit loopback-only server catalog finder; **Cloud models** manages optional API routes; **Usage & limits**
shows actual recorded usage and the optional local request cap.
**Privacy & access** links directly to plugin grants, paired devices and
schedules, while **Data & backup** handles library locations and recovery.
The menu bar panel offers quick workspace actions, a safe model status
summary, recent usage, direct model settings when setup or reconnection is
needed, and Desktop Chip show/hide controls.
Choose a custom accent color in **Settings → Appearance**, or import/export
a bounded, data-only `.chiptheme` file with light/dark contrast preview.
In **Menu bar & Chip**,
select the classic Pixel mascot, full-bodied Plush Chip or import up to eight
personal PNG/JPEG images into your local library. Existing Pixel selections
are preserved. Personal images use gentle movement and status markers.

<p align="center">
  <img src="docs/images/desktop-chip-plush-preview.png" width="540" alt="Original full-body Plush Chip in twelve activity poses" />
  <br /><sub>Plush Chip activity states from the native renderer.</sub>
</p>

Organize **Sections → Projects → chats** in the sidebar. Create a section,
then create or move projects into it; unsectioned projects stay inside the
Sections area. Standalone chats can belong directly to a section. Pinned or
archived chats take display priority. Removing a section never deletes its
projects, conversations, drafts, folder links or permission policy.

<p align="center">
  <img src="docs/images/stats-preview.png" width="720" alt="Chipmunk Stats showing example request counts, tokens and an optional rolling usage limit" />
  <br /><sub>Stats in dark mode, with synthetic example usage.</sub>
</p>

Stats includes an accessible rolling activity chart for recorded attempts and
completed outcomes, rather than an inferred provider account quota.

<p align="center">
  <img src="docs/images/usage-activity-preview.png" width="620" alt="Native rolling usage activity chart showing completed and other recorded attempts" />
  <br /><sub>Actual native usage activity with synthetic recorded attempts.</sub>
</p>

**Data &amp; backup → Optimize library storage** previews eligible old scheduled
results and intermediate artifact revisions. Each category has a separate
confirmation; current chats, artifacts, project files, credentials and backups
elsewhere are not deleted by this feature.

<p align="center">
  <img src="docs/images/storage-optimization-preview.png" width="690" alt="Native library storage optimization review with exact eligible old scheduled results and artifact revision options" />
  <br /><sub>Actual local storage review with disposable synthetic records.</sub>
</p>

<p align="center">
  <img src="docs/images/settings-preview.png" width="720" alt="Searchable Chipmunk Settings with workspace, model, privacy and library categories" />
  <br /><sub>Settings: common preferences are available in one place.</sub>
</p>

See the [workspace user guide](docs/User-guide.md#workspace) for controls,
shortcuts, individual features and limitations.

<p align="center">
  <img src="docs/images/workspace-search-preview.png" width="650" alt="Unified local workspace search with synthetic document and task results" />
  <br /><sub>Workspace search runs privately and uses no model call.</sub>
</p>

**Chip personal notes:** optional, owner-written local preferences per selected
provider. Review/edit notes and explicitly include them in one next Mac reply;
no automatic memory mining, cross-provider sharing or remote-device grant.

### MiniChips team review

Use **Team review** in the MiniChips room to choose several independent
contributors and, optionally, a separate final synthesizer. Each receives the
same brief without being influenced by earlier reports; the synthesizer then
combines completed contributions and identifies disagreement or remaining
verification. Review the recipient plan before sending, stop or resume
unfinished work, and save an attributable task report in Artifacts.
Local HTTP routes can explicitly run two or three independent requests at a
time; the compatible server may queue them. Apple Intelligence uses serial
execution. A partial batch never automatically reruns or synthesizes incomplete
reports. A retry verifies the original parallel route and profile.

Ordinary sequential handoffs and private teammate conversations remain
available. For structured team reviews, retry preserves original turn
profiles and models. If an unfinished teammate’s role, instructions or
resolved model changed, restore those choices or start a new review.
Ordinary sequential handoff may use current profiles/models for unfinished
work, so inspect report attribution before comparing runs. [MiniChips workflow guide](docs/User-guide.md#minichips).

<p align="center">
  <img src="docs/images/minichips-plan-preview.png" width="720" alt="MiniChips team room with three selected teammates, an independent review plan and a draft task" />
  <br /><sub>MiniChips review plan with synthetic task text and local model labels.</sub>
</p>

### Coding with evidence

Try **Code** (⌘6) from a new chat. **Create practice project…** offers
two small Python challenges. Pick **Count pages**, review each file in a
temporary folder, then choose **Review guided repair**. Eleven records on
pages of five should need three pages. Inspect the baseline to see where
the original code loses one.

For your own trusted folder, open **More → Code → Guided coding task**.

1. Choose the project, relevant existing files and a supported named check.
2. Review the exact command and approve a baseline run.
3. Draft changes or allow the local model to propose replacements using
   only your reviewed source snapshots and actual test-output excerpt.
4. Review each diff. For eligible Python proposals, **Test a copy…** lets
   you run one protected unittest in the bundled restricted worker before
   writing. You can return to the editor or explicitly apply the edit.
5. Separately approve the verification run. Inspect the real exit status and
   whether the runner reported executed tests. Zero matching tests or an
   unconfirmed output count is not a verified named check. If it fails, up to
   three owner-controlled repair rounds are available where evidence supports it.

**Save checkpoint… → Minimal JSON** records file counts and observed results
without commands, paths, logs, goals or project text. **Preview receipt…** shows
the same summary the iPhone companion can read offline. The export describes
a past run and carries no authority to run, edit or pair.

Code-specific settings let you adjust font size, syntax colors, the line
number gutter and default indentation without changing project bytes.

<p align="center">
  <img src="docs/images/code-settings-preview.png" width="380" alt="Native Code settings with font size, gutter, syntax and indentation controls" />
  <br /><sub>Native Code editor preferences, captured with synthetic source.</sub>
</p>

The native Code workspace includes tabs, syntax-colored source and a
working-copy editor with line numbers, Find, indentation and native undo/redo.
Saving the working copy opens an exact diff; it does not silently change the
project. A Guided task can request an explicitly reviewed named test or an
eligible isolated Python observation before presenting a repair.

<p align="center">
  <img src="docs/images/coding-workspace-preview.png" width="720" alt="Native Chipmunk Code workspace showing guided task, file tabs, syntax-colored source and explicit review controls" />
  <br /><sub>Actual native Code workspace captured with disposable synthetic source.</sub>
</p>

Code also includes exclusive creation of one reviewed source/text file
under an existing project folder, recognized diagnostic navigation, and
journal-backed multi-file recovery/undo where saved file versions still match.

The edit journal supports exact-version recovery and undo of saved edits.
Guided task recovery saves inspected goal/path/runner setup, bounded receipts
and file fingerprints; restoring a setup still requires a fresh source review
and baseline. No previous approval is reused. **Plan** requests only reviewed
candidates with explicit source preview. **Git history** offers read-only local commit/branch comparisons and bounded, source-free copy summaries; **Working changes** separately supports a reviewed index-only unstage and exact saved undo without changing disk files. **Project Search** gives exact-version text/symbol navigation.

Nothing applies or retries merely because a model suggests it. The check
runner uses supported command presets, not arbitrary model-generated shell
commands. Project scripts execute with your account's permissions; run
checks only in trusted projects. Review changes and test outcomes yourself.

Gradle and Maven checks require a compatible local JDK and executable runner
or supported project wrapper. Rust and Go checks use offline dependency
settings; pytest requires an installed runner and explicit root configuration.
.NET VSTest and build-only presets require an unambiguous root manifest and
previously restored dependencies. Offline flags are not a network sandbox;
build code and wrapper bootstrap retain the Mac account’s permissions.

[Real-task coding guide](docs/Coding-real-task-guide.md) ·
[Current roadmap and benchmark plan](docs/ROADMAP-delivery-audit.md) · [Reproducible coding comparison fixtures](docs/Coding-comparison-fixtures.md)

### Code Subagents

The current implementation adds **Subagents** in Code for a guided review
of explicitly selected source snapshots (up to six files, 48 KB). Choose
2–6 different reviewer roles, inspect the sources and proposed call count,
then approve the bounded review. Each role receives independent context.
Apple Intelligence runs serially; explicitly choose a two- or three-contributor
wave on a compatible local HTTP route. The server can queue requests. Optional
synthesis runs only after all required contributors succeed. Stop the review
or save its attributed result in
Artifacts. Up to 24 scoped reports are checkpointed locally with completed and
interrupted states, inspect/rename/delete and explicit Artifact export, never
automatic replay. Subagents do not run tests, edit files, invoke tools, send
messages or perform external writes. Local fixture tests and an actual Apple on-device reviewer/synthesis task
verified the independent calls and artifact handoff. Model findings still
need human verification. Parallel reviews provide separate streams and durable
partial checkpoints, not an automatic retry or speed guarantee. This is not
autonomous coding or proof of OpenCode/Grok parity.

## Model choices

| Model source | Setup | Where inference runs |
| --- | --- | --- |
| Apple Intelligence | Select Apple Intelligence in the model picker when available. | Apple's on-device system model on the Mac |
| Compatible local models | Connect a loopback OpenAI-compatible server (for example, oMLX, Ollama or LM Studio) and pick a model. | Your selected local server |
| OpenAI / Anthropic / Gemini / Grok API | Supply your own API key and review each proposed cloud request. Optionally remember the key on this Mac in Keychain; reconnect explicitly. | The selected external provider; charges may apply |

Chipmunk has verified local oMLX/Qwen and Apple on-device workflows. Server,
model and tool compatibility depends on the selected runtime; the table
does not imply that every model or configuration has been qualified.
Cloud requests are optional, and there is no automatic switch from local
inference to a paid route.
The optional Gemini and Grok text routes and per-provider remembered-key
workflow are verified through local synthetic transports, not live paid
accounts. Chat subscriptions do not automatically confer API access.

**Apple on-device usage:** Apple documents
[no per-request inference charge](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/) for the local model, with no published fixed foreground message allowance. [System conditions can rate-limit work](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
No separate API key is required for Chipmunk's built-in Apple route. It
requires macOS 26 or later, an eligible Mac, Apple Intelligence enabled and
its language assets ready. Context size, language support, model availability,
system resources and concurrency still impose limits. This is not unlimited
context or guaranteed uninterrupted generation, and Chipmunk does not use
Apple's Private Cloud Compute route for this feature.

[Model setup, credentials and billing details](docs/User-guide.md#model-choices)

Open **More → Stats** (or `/stats`) to view counts recorded by Chipmunk, actual token usage when a provider reports it, and a rolling request limit you can choose. Unknown provider quotas or allowance renewal times remain unknown; changing the app cap does not change an external subscription, bill or provider limit.

## Plugins

Extensions use explicit project grants and service connections. Reviewed
writes have separate permission from searches and are one-use decisions.

| Integration | Available workflows |
| --- | --- |
| GitHub | Search issues/PRs and review diffs; reviewed issue creation and issue/PR comments through an authorized GitHub CLI connection. |
| Gmail | Search threads; review and create drafts, or explicitly confirm a single-recipient email with an authorized manual token. |
| Slack | Search permitted messages; review and post a standalone message to an existing, non-shared channel you belong to. |
| Linear | Search issues; review and create an issue in an authorized team. |
| Sentry | Search organization errors; review and add an issue comment in the connected organization. |
| Context7 | Look up library documentation and examples. |
| Brave Search | Retrieve web result links and snippets. |

Read the [service table and connection guide](docs/User-guide.md#plugins)
before configuring an account. Each write needs an explicit project-level
grant, an existing owner-provided token with provider permissions (or the
authorized GitHub CLI login), and an exact, one-time approval. Chipmunk
does not request broader permissions automatically. Search-only connections
stay read-only; Brave and Context7 have no write actions. Bulk sends, Slack
DMs/shared-channel posts, arbitrary API mutations, PR review submission and
other undocumented writes are unsupported. Live provider-account
qualification remains separate.

A separate native **Plugins → On this Mac · Calendar & Reminders** adapter
supports explicit OS authorization, bounded local agenda review and
individually approved event/reminder creation. It does not edit/delete
existing items or create invitations. Selected calendar accounts may sync
externally; the OS permission and live account behavior still need
qualification. See the [native agenda guide](docs/User-guide.md#native-calendar-and-reminders).

For your own extensions, open **Plugins → Manage custom plugins…** to register
a local loopback HTTP MCP server, discover its advertised tools, inspect the
full descriptor and exact JSON arguments, and explicitly approve one call.
The local protocol path is verified with a disposable echo server as well as
fixture tests. It is not a generic remote connector or automatic tool runner;
custom servers must be started by their owner, and their own actions may
access other files or networks. No arbitrary headers or automatic tool calls.

## Data, privacy and permissions

- Local routes use your selected host and local library. Cloud requests
  and plugin searches explicitly disclose their destinations.
- Linking a project folder does not grant unrestricted model access.
  Review file contents or selected excerpts before submitting them.
- Device Link binds locally; any remote access requires your own private
  connection, a matched fingerprint, and an explicit device grant.
- Scheduled work runs only while Chipmunk is open and its Mac is available.
- Model output and tool results are not treated as authorization or proof
  of a completed action.

### Carry an artifact between libraries (qualification pending)

Use an artifact’s options menu to **Export portable artifact…**. Export the
current title, type and text; optionally include saved versions or copied
source evidence. The separate `.chipartifact` copy is not encrypted, so
review the selected fields and destination. In Artifacts, select
**Transfer → Import portable artifact…**, review the preview and import
as a new unlinked artifact. Existing artifacts are never overwritten, and
the copy does not include project access, pins, local identities or
provider credentials. Plain-text export remains available for ordinary editors.

For a related document collection, choose **Transfer → Export artifact packet…**
and explicitly check 2–20 artifacts. Review current text and optionally
include saved versions, copied source notes and relationships between checked
documents; all three additional options are off by default. The unencrypted
`.chippacket` (16 MB limit) contains no original local IDs, tags, pins, project
grants or credentials. **Transfer → Import artifact packet…** previews the
manifest and creates all-new unfiled artifact, revision and source identities
in a single transaction. Only included relationships remap between these
new copies. These workflows await final combined-candidate qualification.

### Back up and restore a library

Use **Settings → Data & backup → Back up** to export an unencrypted
`.chipbackup` file. Restore it into a separate library; choose the
library on launch, and review paused restored schedules before enabling them.
Keep backup files private and never share them as ordinary bug-report
attachments. [Backup, restore, and recovery instructions](docs/User-guide.md#back-up-and-restore-a-library).

## Project status

Chipmunk is independently developed and currently qualified as a local
Mac candidate. The implementation includes native Swift components and
the preserved original Node/web prototype. The latest development pass
includes real local coding fixtures with actual test output and a
bounded repair workflow. No product-superiority or universal compatibility
claim is implied.

- [1.0.0 preview release notes](docs/Release-notes-1.0.0.md)
- [Progress and verification record](V1_PROGRESS.md)
- [Current scope and remaining qualification](docs/Mac-roadmap-status.md)
- [Roadmap delivery audit and competitive benchmark plan](docs/ROADMAP-delivery-audit.md)
- [Mac release and rollback guide](docs/Mac-release.md)
- [Device Link](docs/Workspace-Device-Link.md) · [Single-item Mac Link](docs/Mac-Link.md)
- [Original Node prototype testing notes](docs/User-guide.md#original-nodeweb-prototype)

Physical-device interoperability, live provider/account checks,
accessibility and broader distribution are still open qualification steps.
For reproducible findings, use the [bug report template](.github/ISSUE_TEMPLATE/bug_report.md).
Keep logs sanitized and never include credentials, private chats, or pairing codes.

## Why I started Chipmunk

I started Chipmunk after running local models on my Mac Studio and
connecting to them from my MacBook. The workflow required separate
configuration, a tunnel and a CLI, and I couldn't reliably continue the same
conversation on my phone. I wanted one place for ordinary questions,
personal assistance, and projects without having to rebuild that setup
each time. Chipmunk is my attempt to make those tools feel like one
workspace.

## Development attribution

Claude Code contributions to Chipmunk are made using my locally hosted AI models. Claude Code is the tool used to work with those models.

Donghui Kim sets the product direction. AI contributions are acknowledged
through co-author credit only when Donghui explicitly requests it. Co-author
credit is not added by default. Development and verification are documented
in the [progress log](V1_PROGRESS.md).

## License

[MIT](LICENSE)

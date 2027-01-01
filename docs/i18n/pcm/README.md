<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Chipmunk app icon" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Na your model, na your workspace, na your decision.</strong></p>

<p align="center">AI workspace for macOS wey put local processing first, plus iPhone companion wey we still dey develop.</p>

<p align="center">
  <a href="#kwik-start">Kwik start</a> ·
  <a href="#workspace">Features</a> ·
  <a href="#model-options">Model</a> ·
  <a href="../../../docs/User-guide.md">User guide</a> ·
  <a href="#project-status">Project status</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <strong>Nigerian Pidgin</strong> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">All languages</a></p>

Chipmunk bring everyday chats, personal assistants, documents and coding wey
require your approval together for one native app. Use model for your Mac,
arrange and keep your work locally, then continue through a paired device when
your host dey available. Na you choose the files, accounts and operations wey
the assistant fit access.

> **Development status:** macOS 1.0.0 (100) dey available as New Year Preview
> for GitHub, make owners fit evaluate am by themselves with trusted projects.
> E no be production release wey don qualify for customers or get Apple
> notarization. The iPhone companion don pass simulator and unsigned-build
> verification; installation and pairing with physical device still need
> qualification.

## Kwik start

### macOS

You don build the Mac app? Open am. If new profile qualify, e go automatically
choose Apple's free on-device model when the model dey available. E no need
server, API key, account or cloud fallback. If that model no dey available,
Chipmunk go tell you why and offer local server setup wey you fit choose.
You still fit browse chats, artifacts and project files without any model.

To build from source, you need full Xcode wey you don select and Apple silicon
Mac for the tested local package. The app's minimum macOS deployment target
na 13.0. Individual features get their own OS, hardware or connection
requirements.

Run from the repository root:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

To build and verify the optimized local candidate (plus optional Python
worker wey get separate restrictions):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

Local startup diagnostic open temporary profile against synthetic loopback
stream, including saved history and tokens wey dem report. E no query model
or actual provider account. Use `bash Tools/qualify-local.sh --help` for
native layout and local toolchain fixtures wey you fit opt into.

Na the explicit build step dey fetch the pinned Python runtime, no be when
you dey use the app. If your candidate build bundle the runtime, you no need
install Python for isolated checks. The ordinary app fit build without that
optional cache too.

Start with temporary library (first quit any Chipmunk process wey dey run):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode separate app data; e **no be** OS sandbox. The optional
[isolated Python check](../../../docs/Isolated-Python.md) na separate worker
wey App Sandbox restrict. E dey available only for builds wey bundle the
verified runtime. E run one synchronous unittest wey you don explicitly
review inside temporary copy. E no ever write to the original project, and e
no fall back to ordinary trusted check. Other project runs still use the
normal Mac permissions.

For installation, rollback and the systems wey dem support, read the
[Mac release guide](../../../docs/Mac-release.md). The public preview dey as
ZIP with matching checksum, no be notarized installer.

### Install GitHub release

Download the current preview ZIP and matching SHA-256 checksum from the
[official GitHub Releases page](https://github.com/ChipmunkLabs/chipmunk/releases).
The Mac package wey dem test na for Apple silicon (arm64). macOS 13.0 na
deployment target, no be guarantee say all features go work for that OS.
Apple Intelligence needs eligible Mac wey dey run macOS 26 or newer.
Prefer release wey **Developer ID sign and Apple notarize**.

For Mac, compare the archive with the checksum from the same release. For
example, run dis command for Terminal inside Downloads:
`shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`. Replace the example filename
with the checksum file wey you download. No install am if the values no
match. Double-click the ZIP wey you don verify to extract am, then move the
whole `Chipmunk.app` bundle go Applications. If you wan replace older build,
quit Chipmunk, back up your library, and keep copy of the previous app before
you open the new one.

Local or community preview wey dem clearly label fit use ad-hoc signing
instead of Apple notarization. macOS fit warn you say e no fit verify the
developer. If the checksum match, e show say your download match the
published checksum; that alone no prove say you fit trust who publish am.

Only if you trust the source and you don verify the download, try open the
app. Then follow
[Apple's per-app approval instructions](https://support.apple.com/en-us/102445)
for **System Settings → Privacy & Security → Open Anyway** if that option dey
available. You get choice: notarized builds no need dis step, and e no make
the app trusted by Apple. No disable Gatekeeper or override malware warning.
If you no sure, build from source or wait for notarized release.

Settings → Help & shortcuts get optional **Check for updates** button. E
check the latest public stable release for GitHub only when you click am.
E no ever download or run updates, and e no use your GitHub credentials.
Preview/prerelease versions no dey part of dis stable-release check; for
preview, check the Releases page by yourself. Public releases still dey
separate from local candidates wey dem dey review. Maintainers fit use the
[release signing guide](../../../docs/Release-signing.md) for separate
Apple-notarized build and optional protected GitHub workflow.

### iPhone companion

Open [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) for Xcode.
For simulator tests and unsigned generic iOS build, follow the
[iPhone companion guide](../../../Phone/README.md). Installation on actual
iPhone, signing and pairing private devices still need the owner's approval
separately.

## Workspace

See the [native desktop feature and release review](../../../docs/Desktop-product-research.md)
for design references and synthetic interface previews, and the
[integrated product sprint](../../../docs/Sustained-product-sprint.md) for
newer native screenshots and wetin dem don verify.

| Feature | Wetin you fit do |
| --- | --- |
| Chat | Stream replies, choose the exact local context, branch from saved turn, bookmark messages, switch chats with keyboard, open read-only reference windows, recover drafts and group Projects inside Sections. |
| Chip | Personal assistant with chat, coaching, quiz and brainstorm modes. Saved threads dey separate by provider. |
| MiniChips | Work with teammates wey get names for shared room or direct messages. Review independently, one after another, or explicitly choose bounded parallel batches for compatible local API. Combine results and save task reports wey show who contribute wetin. |
| Code | Search indexed files/symbols, inspect local Git commits and exact diffs, prepare reviewed plan for multiple source files, recover guided coding task setup, preview edits and approve named checks with actual exit status and test evidence. |
| Code Review | Inspect local and GitHub pull-request diffs, compare revisions, make notes for individual lines and request local-model review. |
| Artifacts | Edit with native split source/preview, local Find and outline, reviewed revisions of selected text, project/tag filters and related-artifact links, memos backed by sources and citation review, checklist progress, bounded Markdown/CSV table editing, version history and text, print-style PDF, portable single-artifact export, or checked multi-artifact packet. |
| Schedule | Create reviewed personal routines with local sources, time zones and quiet hours, inspect the inbox, choose whether to pause automatic runs or enable generic macOS result notifications. |
| Activity | Open pending reviews, tasks, results and destinations for recent local receipts from one local page, or review selected summary to copy, use for Artifact, or make Chip draft. |
| Device Link | Explicitly pair Mac or iPhone, browse live activity and exact offered diffs, compare drafts, explicitly share completed saved text, and read from bounded cache wey dey memory only. Coding Monitor, full read-only access and control grants dey separate. |
| Menu bar, Scratchpad and Desktop Chip | Open workspace shortcuts, see model status, local usage and outstanding activity with private details removed, edit selected Scratchpad text, choose whether to dictate on-device or use floating companion. |
| Stats | See actual requests, input/output tokens wey providers report if available, usage per route, rolling 24-hour/7-day totals and optional app request cap with next slot timing. |
| Storage and backups | Measure storage by category, preview cleanup of eligible old read results or intermediate Artifact versions, and back up or restore local library. No automatic deletion. |

**Everyday shortcuts:** `⌘N` starts chat, `⌘F` finds text inside current
conversation, `⌘G` and `⇧⌘G` move between matches, `⌘K` opens commands,
`⌥⌘J` switches chats, and `⌥⌘F` searches your saved local workspace across chats,
artifacts, Chip conversations for the current provider, MiniChips rooms and
schedule. Use file button or `@file` to preview text, PDF text wey dem extract
locally or on-device image OCR before you insert reference. Na only the text
wey you review dem insert; the original document/image no dey upload
implicitly. Supported key-based cloud routes separately offer exact image
preview and one-use upload review. Dem normalize binaries and no keep them
inside chat history. Use `@` to choose reviewed references or teammates and
`/` for actions or prompt templates. Open **Saved prompts** (bookmark icon)
for chat or MiniChips to create and reuse your own fill-in workflows, preview
the filled text, and insert am without sending am. For project chat, the note
icon opens brief for that project; use the context review button to explicitly
include that exact revision in one local reply. Cloud review get separate
brief control wey dem no check by default. Ordinary and linked sends no
automatically include am.

Choose and rearrange optional tools for **Settings → Sidebar** or
**More → Customize sidebar**. The normal More menu get only the hidden tools
and the customization action.

Open Settings with `⌘,`. **General** saves your preferred send shortcut,
optional default reply instructions, text size, reading width, launch
behavior and live reply following. **Local models** get explicit
loopback-only server catalog finder. **Cloud models** manages optional API
routes; **Usage & limits** shows actual recorded usage and optional local
request cap. **Privacy & access** links directly to plugin grants, paired
devices and schedule; **Data & backup** handles library locations and
recovery. Menu bar panel offers quick workspace actions, safe model status
summary, recent usage, direct model settings when setup or reconnection
necessary, and Desktop Chip show/hide controls. Choose custom accent color
for **Settings → Appearance**, or import/export bounded data-only
`.chiptheme` file with light/dark contrast preview. For **Menu bar & Chip**,
choose the classic Pixel mascot, full-bodied Plush Chip, or import up to
eight personal PNG/JPEG images into your local library. Your existing Pixel
selections remain. Personal images use gentle movement and status markers.

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="Original full-body Plush Chip for twelve activity poses" />
  <br /><sub>Plush Chip activity states from the native renderer.</sub>
</p>

Arrange **Sections → Projects → chat** for the sidebar. Create section, then
create or move projects enter am. Projects wey no get section stay inside the
Sections area. Standalone chats fit belong directly to section. Pinned or
archived chats get display priority. If you remove section, e no ever delete
the projects, conversations, drafts, folder links or permission policy.

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats wey show sample request counts, tokens and optional rolling usage limit" />
  <br /><sub>Stats for dark mode, with synthetic example usage.</sub>
</p>

Stats get accessible rolling activity chart for recorded attempts and
completed outcomes, no be estimate of provider account quota.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Native rolling usage chart wey show completed and other recorded attempts" />
  <br /><sub>Actual native usage activity with synthetic recorded attempts.</sub>
</p>

**Data &amp; backup → Optimize library storage** previews eligible old
scheduled results and intermediate artifact revisions. Each category needs
separate confirmation. Dis feature no delete current chats, artifacts,
project files, credentials or backups for other locations.

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Native library storage optimization review with exact eligible old scheduled results and artifact revision options" />
  <br /><sub>Actual local storage review with temporary synthetic records.</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="Searchable Chipmunk Settings with workspace, model, privacy and library categories" />
  <br /><sub>Settings: common preferences dey available for one place.</sub>
</p>

See the [workspace user guide](../../../docs/User-guide.md#workspace) for the
controls, shortcuts, individual features and their limits.

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="Unified local workspace search with synthetic document and task results" />
  <br /><sub>Workspace search dey run privately and e no dey use any model call.</sub>
</p>

**Chip personal notes:** optional local preferences wey the owner write for
each selected provider. Review/edit the notes and explicitly include them
for one next Mac reply. No automatic memory mining, sharing across providers,
or grant to remote device.

### Team review for MiniChips

Use **Team review** for MiniChips room to choose several independent
contributors and, if you like, separate final synthesizer. Each person go
receive the same brief without influence from earlier reports. The
synthesizer then combines completed contributions and points out disagreements
or things wey still need verification. Review recipient plan before you send,
stop or resume unfinished work, and save task report with clear attribution
for Artifacts. Local HTTP routes fit run two or three independent requests
at once if you explicitly choose am; compatible server fit queue them. Apple
Intelligence runs one after another. If only part of a batch complete, e no
automatically rerun or combine incomplete reports. Retry verifies the
original parallel route and profile.

Ordinary handoffs one after another and private teammate conversations still
dey available. For structured team review, retry preserves original turn
profiles and models. If role, instruction or resolved model for unfinished
teammate change, restore those choices or start a new review. Ordinary
sequential handoff fit use current profiles/models for unfinished work, so
check who contribute and which model dem use before you compare runs.
[MiniChips workflow guide](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="MiniChips team room with three selected teammates, independent review plan and draft task" />
  <br /><sub>MiniChips review plan with synthetic task text and local model labels.</sub>
</p>

### Coding wey get evidence

Try **Code** (⌘6) from new chat. **Create practice project…** offers two small
Python challenges. Pick **Count pages**, review each file for temporary folder,
then choose **Review guided repair**. Eleven records, five for each page, suppose
need three pages. Check the baseline to see where original code lose one page.

For folder wey you trust, open **More → Code → Guided coding task**.

1. Choose the project, relevant existing files, and supported named check.
2. Review the exact command, then approve baseline run.
3. Draft changes or allow local model propose replacements with only the
   reviewed source snapshots and actual test output excerpt.
4. Review each diff. For Python proposals wey qualify, **Test a copy…** lets
   you run protected unittest inside the bundled restricted worker before you
   write to the project. You fit return to editor or explicitly apply the edit.
5. Approve verification run separately. Check the real exit status and if
   the runner reports tests wey actually run. If no matching test run, or the
   output count no don confirm, e no count as verified named check. If e fail,
   you get up to three owner-controlled repair rounds where evidence support
   them.

**Save checkpoint… → Minimal JSON** records file counts and observed results
without commands, paths, logs, goals or project text. **Preview receipt…**
shows the same summary wey iPhone companion fit read offline. The export
describes past run; e no carry authority to run, edit or pair devices.

Code-specific settings let you adjust font size, syntax colors, line-number
gutter and default indentation without changing the project bytes.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Native Code settings with font size, gutter, syntax and indentation controls" />
  <br /><sub>Native Code editor preferences, captured with synthetic source.</sub>
</p>

The native Code workspace get tabs, syntax-colored source and working-copy
editor with line numbers, Find, indentation and native undo/redo. Saving your
working copy opens exact diff for review; e no quietly change the project.
Guided task fit request explicitly reviewed named test or eligible isolated
Python observation before e presents repair.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Native Chipmunk Code workspace wey show guided task, file tabs, syntax-colored source and explicit review controls" />
  <br /><sub>Actual native Code workspace wey dem capture with temporary synthetic source.</sub>
</p>

Code also lets you create one reviewed source/text file exclusively under
existing project folder, navigate recognized diagnostics, and use
journal-backed multi-file recovery/undo while saved file versions still
match.

The edit journal supports recovery and undo for the exact version of saved
edits. Guided task recovery saves inspected goal/path/runner setup, bounded
receipts and file fingerprints. If you restore setup, you still need fresh
source review and baseline. E no reuse old approval. **Plan** requests only
reviewed candidates with explicit source preview. **Git history** offers
read-only local commit/branch comparison and bounded copy summaries wey no
contain source. **Working changes** separately supports reviewed
index-only unstage and exact saved undo without changing files for disk.
**Project Search** lets you navigate text/symbols for the exact version.

Nothing gets applied or retried just because model suggest am. The check
runner uses supported command presets, no be any arbitrary shell commands
wey model generate. Project scripts run with your account's permissions;
run checks only for trusted projects. Review changes and test outcomes
yourself.

Gradle and Maven checks require compatible local JDK and executable runner
or supported project wrapper. Rust and Go checks use offline dependency
settings. pytest needs installed runner and explicit root configuration.
.NET VSTest and build-only presets need root manifest wey no get ambiguity
and dependencies wey you don restore. Offline flags no be network sandbox;
build code and wrapper bootstrap still get Mac account permissions.

[Real-task coding guide](../../../docs/Coding-real-task-guide.md) ·
[Current roadmap and benchmark plan](../../../docs/ROADMAP-delivery-audit.md) · [Reproducible coding comparison fixture](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

The current implementation adds **Subagents** for Code to guide reviews for
source snapshots wey you explicitly choose (up to six files, 48 KB). Choose
2–6 different reviewer roles, inspect the source and proposed number of
calls, then approve the bounded review. Each role gets independent context.
Apple Intelligence runs one after another. Explicitly choose wave with two
or three contributors on compatible local HTTP route; the server fit queue
their requests. Optional synthesis runs only after all required contributors
succeed. Stop review or save the result with attribution in Artifacts.
Up to 24 reports with defined scope get local checkpoints with completed
and interrupted status. You fit inspect, rename, delete or explicitly export
them to Artifact; e no ever replay automatically. Subagents no run tests,
edit files, invoke tools, send messages or write to external services. Local
fixture tests and actual Apple on-device reviewer/synthesis task don verify
the independent calls and artifact handoff. Model findings still need human
verification. Parallel reviews provide separate streams and durable partial
checkpoints, no be automatic retry or speed guarantee. Dis no be autonomous
coding or proof say Chipmunk match OpenCode/Grok.

## Model options

| Model source | Setup | Where inference dey run |
| --- | --- | --- |
| Apple Intelligence | Choose Apple Intelligence for model picker when e dey available. | Apple's on-device system model for the Mac |
| Compatible local models | Connect loopback OpenAI-compatible server (like oMLX, Ollama or LM Studio) and choose model. | Your selected local server |
| OpenAI / Anthropic / Gemini / Grok API | Supply your own API key and review each proposed cloud request. Choose whether to remember key for this Mac through Keychain; reconnect explicitly. | The external provider wey you choose; charges fit apply |

Chipmunk get verified local oMLX/Qwhen and Apple on-device workflows.
Compatibility of servers, models and tools depends on the runtime wey you
choose; the table no mean say every model or configuration don qualify. Cloud
requests dey optional, and e no automatically switch from local inference to
paid route. Optional Gemini and Grok text routes and per-provider
remembered-key workflows don get verification through local synthetic
transports, no be live paid accounts. Chat subscriptions no automatically
give API access.

**Apple on-device usage:** Apple document
[no per-request inference charge](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
for local model, without published fixed allowance for foreground messages.
[System conditions fit limit the rate of work](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
The Apple route wey dey built into Chipmunk no need separate API key. E needs
macOS 26 or newer, eligible Mac, Apple Intelligence wey you don enable and
language assets wey don ready. Context size, language support, model
availability, system resources and concurrency still get limits. Dis no mean
unlimited context or guarantee say generation no go interrupt. Chipmunk no
use Apple's Private Cloud Compute route for dis feature.

[Model setup, credential and billing details](../../../docs/User-guide.md#model-choices)

Open **More → Stats** (or `/stats`) to see counts wey Chipmunk record, actual
token usage when provider report am, and rolling request limit wey you fit
choose. Unknown provider quotas or allowance renewal times still remain
unknown; changing app cap no change external subscription, bill or provider
limits.

## Plugins

Extensions use explicit project grants and service connections. Reviewed
writes get permission wey separate from searches, and each approval na
for one use only.

| Integration | Workflow wey dey available |
| --- | --- |
| GitHub | Search issues/PRs and review diffs; create issues and comments for issues/PRs after review through authorized GitHub CLI connection. |
| Gmail | Search threads; review and create drafts, or explicitly confirm email to one recipient with authorized manual token. |
| Slack | Search messages wey you get permission for; review and post standalone message to existing non-shared channel wey you belong to. |
| Linear | Search issues; review and create issue inside authorized team. |
| Sentry | Search organization errors; review and add issue comment inside connected organization. |
| Context7 | Look up library documentation and examples. |
| Brave Search | Retrieve links and snippets from web results. |

Read the [service table and connection guide](../../../docs/User-guide.md#plugins)
before you set up account. Every write needs explicit project-level grant,
existing token wey owner provide with provider permissions (or authorized
GitHub CLI login), and exact one-time approval. Chipmunk no automatically ask
for wider permissions. Search-only connections remain read-only. Brave and
Context7 no get write actions. Bulk sends, posts for Slack DMs/shared channels,
arbitrary API mutations, submission of PR reviews, and other undocumented
writes no dey supported. Qualification for actual live provider accounts
still dey separate.

The separate native adapter **Plugins → On this Mac · Calendar & Reminders**
supports explicit OS authorization, bounded review of local agenda, and
event/reminder creation wey you approve one by one. E no edit/delete existing
items or create invitations. Selected calendar accounts fit sync externally;
OS permissions and actual account behavior still need qualification. See the
[native agenda guide](../../../docs/User-guide.md#native-calendar-and-reminders).

For your own extensions, open **Plugins → Manage custom plugins…** to register
local loopback HTTP MCP server, discover tools wey e advertise, inspect full
descriptor and exact JSON arguments, then explicitly approve one call. Dem
verify the local protocol path with temporary echo server and fixture tests.
E no be generic remote connector or automatic tool runner. Custom server
owners must start their own servers, and those servers' own actions fit access
other files or networks. No arbitrary headers or automatic tool calls.

## Data, privacy and permission

- Local routes use the host wey you choose and your local library. Cloud
  requests and plugin searches show their destinations explicitly.
- Linking project folder no grant model access without limits. Review file
  contents or selected excerpts before you submit them.
- Device Link binds locally. Any remote access needs your own private
  connection, fingerprint wey match, and explicit device grant.
- Scheduled work runs only when Chipmunk open and the Mac dey available.
- Model output and tool results no count as authorization or proof say action
  don complete.

### Carry one artifact go another library (qualification dey pending)

Use the artifact options menu to **Export portable artifact…**. Export the
current title, type and text; choose whether to include saved versions or
copied source evidence. The separate `.chipartifact` copy no dey encrypted, so
review selected fields and destination. For Artifacts, choose
**Transfer → Import portable artifact…**, review preview and import am as new
unlinked artifact. E no ever overwrite existing artifacts; the copy no contain
project access, pins, local identities or provider credentials. Plain-text
export still dey available for ordinary editors.

For collection of related documents, choose **Transfer → Export artifact
packet…** and explicitly check 2–20 artifacts. Review current text; choose
whether to include saved versions, copied source notes and relationships
between checked documents. All three extra options dey off by default. The
unencrypted `.chippacket` (16 MB limit) no contain original local IDs, tags,
pins, project grants or credentials. **Transfer → Import artifact packet…**
previews the manifest and creates completely new unfiled artifact, revision
and source identities for one transaction. Na only relationships wey you
include dem go map between the new copies. These workflows still dey wait
for final combined-candidate qualification.

### Back up and restore library

Use **Settings → Data & backup → Back up** to export unencrypted
`.chipbackup` file. Restore am inside separate library; choose that library
when you launch and review paused restored schedules before enabling them.
Keep backup files private and never share them as ordinary bug-report
attachments.
[Backup, restore, and recovery instructions](../../../docs/User-guide.md#back-up-and-restore-a-library).

## Project status

Dem dey develop Chipmunk independently, and e don qualify as local Mac
candidate for now. The implementation get native Swift components and the
original Node/web prototype wey dem keep. The latest development pass includes
real local coding fixtures with actual test output and bounded repair workflow.
E no make claim say the product better pass others or get universal
compatibility.

- [1.0.0 preview release notes](../../../docs/Release-notes-1.0.0.md)
- [Progress and verification record](../../../V1_PROGRESS.md)
- [Current scope and remaining qualification](../../../docs/Mac-roadmap-status.md)
- [Roadmap delivery audit and competitive benchmark plan](../../../docs/ROADMAP-delivery-audit.md)
- [Mac release and rollback guide](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Single-item Mac Link](../../../docs/Mac-Link.md)
- [Original Node prototype testing notes](../../../docs/User-guide.md#original-nodeweb-prototype)

Physical-device interoperability, live provider/account checks, accessibility,
and wider distribution still need qualification. For findings wey people fit
reproduce, use the [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md).
Remove private details from logs, and never include credentials, private chats
or pairing codes.

## Wetin make I start Chipmunk

I start Chipmunk after I run local models for my Mac Studio and connect to them
from my MacBook. The workflow need separate configuration, tunnel and CLI, and
I no fit reliably continue the same conversation for my phone. I want one
place for everyday questions, personal assistance and projects without
having to set everything up again each time. With Chipmunk, I dey try bring all
those tools together for one workspace.

## Who did dis development

Contributions wey Claude Code make for Chipmunk use my locally hosted AI models.
Claude Code na the tool wey dem use to work with those models.

Donghui Kim sets the product direction. AI contributions get co-author credit
only if Donghui explicitly request am. Dem no add co-author credit by default.
Development and verification dey inside the [progress log](../../../V1_PROGRESS.md).

## License

[MIT](../../../LICENSE)

<sub>Dem translate dis document from the English source commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>. Na the English document be the official source. Dis translation still dey wait for native-speaker review.</sub>

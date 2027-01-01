<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="picha app Chipmunk" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Na your model, na your workspace, na your decision.</strong></p>

<p align="center">AI workspace wey dey put local first for macOS, plus iPhone companion wey dey come.</p>

<p align="center">
  <a href="#kwik-start">Kwik start</a> ·
  <a href="#workspace">Feature</a> ·
  <a href="#model-options">Model</a> ·
  <a href="../../../docs/User-guide.md">User guide</a> ·
  <a href="#project-status">Project status</a> ·
  <a href="CONTRIBUTING.md">Contribut</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <strong>Nigerian Pidgin</strong> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">Index</a></p>

Chipmunk bring everyday conversation, personal assistant, document and
approval-first coding together for one native app. Use one model for your Mac,
keep your work organized for local, and continue am through one paired device
wen your host dey available. Na you choose which file, account and operation
make the assistant fit access.

> **Development status:** macOS 1.0.0 (100) dey available as New Year Preview
> for GitHub so trusted-project, owner-operated evaluation dey happen. E no be
> customer-qualified or notarized production release. iPhone companion get
> simulator and unsigned-build verification; installation and real-device
> pairing still need qualification.

## Kwik start

### macOS

You don build Mac app already? Open am. Fresh eligible profile go automatically
select Apple free on-device model wen e dey available, without server, API key,
account or cloud fallback. Wen e no dey available, Chipmunk go explain the
reason and offer explicit local-server setup; browsing chat, artifact and
project file still dey available even without model.

Building from source need full Xcode wey you select plus one Apple silicon Mac
for the tested local package. Minimum macOS deployment target for the app na
13.0; individual feature get their own OS, hardware or connection requirement.

From repository root:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

To build and verify the optimized local candidate (including the optional
separately restricted Python worker):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

The local startup diagnostic go open one disposable profile against synthetic
loopback stream, including saved history and reported token. E no go query one
model or real provider account. Use `bash Tools/qualify-local.sh --help` for
opt-in native layout and local toolchain fixture.

The pinned Python runtime na the explicit build step go fetch am, no be for
application use time. One bundled candidate no need you install Python for
isolated check. The ordinary app fit also build without that optional cache.

Start with one disposable library (quit any existing Chipmunk process first):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode go separate app data; e **no be** one OS sandbox. The optional
[isolated Python check](../../../docs/Isolated-Python.md) na separate
App Sandbox-restricted worker wey dey available only for build wey bundle the
verified runtime. E go run one explicitly reviewed synchronous unittest for one
disposable copy. E never write the original project and e no go fall back to
one ordinary trusted check. Other project run keep normal Mac permission.

For installation, rollback and supported system, read the
[Mac release guide](../../../docs/Mac-release.md). Dem dey provide the public
preview as ZIP with matching checksum, no be notarized installer.

### Instal one GitHub release

Download the ZIP of current preview and the matching SHA-256 checksum from the
[official GitHub Releases page](https://github.com/ChipmunkLabs/chipmunk/releases).
The tested Mac package na Apple silicon (arm64); macOS 13.0 na e deployment
target, no be guarantee say every feature go work for that OS.
Apple Intelligence need one eligible Mac for macOS 26 or above.
Prefer release wey **Developer ID-signed and Apple-notarized**.

For one Mac, verify the archive against the checksum from the same release
(for example, for Terminal inside Downloads, run
`shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`, replacing the example with the
checksum filename wey you download). Make you no install am wen the value
differ. Double-click the ZIP wey you verify make e extract, then move the
entire `Chipmunk.app` bundle go Applications. Wen you dey replace older build,
quit Chipmunk, backup your library, and keep one copy of the previous app
before you open the new one.

One clearly labeled local or community preview fit be ad-hoc signed instead of
Apple-notarized. macOS fit warn say e no fit verify the developer. Matching
checksum go check the download against the published checksum; by e alone, e no
dey establish trust for e publisher.

Only wen you trust the source and you don verify the download, try open the
app, then follow [Apple's per-app approval instructions](https://support.apple.com/en-us/102445)
for **System Settings → Privacy & Security → Open Anyway** wen that option dey
available. Na optional am, e no required for notarized build, and e no go make
the app Apple-trusted. Make you no disable Gatekeeper and no override one
malware warning. Wen you unsure, build from source or wait for notarized
release.

Settings → Help & shortcuts include one optional **Check for updates** button.
E go check the latest public stable release for GitHub only wen you click am,
e never download or execute update, and e no dey use your GitHub credential.
Preview/prerelease version no part of this stable-release check; review the
Releases page manually for preview. Public release dey separate from local
review candidate. Maintainer fit use the [release signing guide](../../../docs/Release-signing.md)
for the separate Apple-notarized build and the optional protected GitHub
workflow.

### iPhone companion

Open [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) for Xcode.
For simulator test and unsigned generic iOS build, follow the
[iPhone companion guide](../../../Phone/README.md). Actual iPhone installation,
signing and private-device pairing still na separate owner-approved step.

## Workspace

See the [native desktop feature and release review](../../../docs/Desktop-product-research.md)
for design reference and synthetic interface preview, and the [integrated
product sprint](../../../docs/Sustained-product-sprint.md) for newer native
screenshot and verification scope.

| Feature | Wetin you fit do |
| --- | --- |
| Chat | Stream reply, choose exact local context, branch from one saved turn, bookmark message, switch chat with keyboard, open read-only reference window, recover draft and group Projects inside Sections. |
| Chip | One personal assistant with chat, coaching, quiz and brainstorm mode. Saved thread stay separate by provider. |
| MiniChips | Work with named teammate for shared room or direct message. Review am independently for sequence, or explicitly use bounded parallel batch for one compatible local API, then synthesize am and save attributable task report. |
| Code | Search indexed file/symbol, inspect local Git commit and exact diff, build one explicit reviewed multi-file source plan, recover one guided coding task setup, preview edit and approve named check run with actual exit and observed test evidence. |
| Code Review | Inspect local and GitHub pull-request diff, compare revision, take line-level note and request one local-model review. |
| Artifacts | Native source/preview split editing, local Find and outline, reviewed selected-text revision, project/tag filter and related-artifact link, source-backed memo and citation review, checklist progress, bounded Markdown/CSV table editing, version history and text, print-style PDF, portable single-artifact export, or checked multi-artifact packet. |
| Schedule | Create reviewed personal routine with local source, time zone and quiet hours, inspect the inbox, optionally pause automatic run or enable generic macOS result notification. |
| Activity | Open pending review, task, result and recent local-receipt destination from one local page, or review one selected digest for copy, Artifact or Chip draft. |
| Device Link | Explicitly pair Mac or iPhone, browse live activity and exact offered diff, compare draft, share completed saved text explicitly, and use bounded memory-only cached read. Coding Monitor, full read-only, and control grant na separate. |
| Menu bar, Scratchpad and Desktop Chip | Open workspace shortcut, see model state, local usage and redacted outstanding activity, edit selected Scratchpad text, optionally dictate on-device and use one floating companion. |
| Stats | Actual request, provider-reported input/output token wen e dey available, per-route usage, rolling 24-hour/7-day total and one optional app-level request cap with next slot timing. |
| Storage and backups | Measure categorized storage, preview cleanup of eligible older read result or intermediate Artifact version, and backup or restore one local library. No automatic deletion. |

**Everyday shortcut:** `⌘N` start one chat, `⌘F` find text inside the current
conversation, `⌘G` and `⇧⌘G` move between match, `⌘K` open command,
`⌥⌘J` switch chat, and `⌥⌘F` search the saved local workspace across chat,
artifact, current-provider Chip conversation, MiniChips room and schedule.
Use the file button or `@file` to preview text, locally extracted PDF text or
on-device image OCR before you insert one reference. Only the reviewed text na
e get insert; dem never implicitly upload the original document/image.
Supported key-based cloud route separately offer exact image preview and
one-use upload review. Dem normalize binary and dem no dey retain am for chat
history.
Use `@` to select reviewed reference or teammate
and `/` for action or prompt template.
Open **Saved prompts** (bookmark icon) for chat or MiniChips make you create
and reuse your own fill-in workflow, preview the text wey dem fill and insert
am without send am.
In one project chat, the note icon go open one per-project brief; use the
context review button to explicitly include that exact revision for one local
reply.
Cloud review get separate unchecked brief control. Ordinary and linked send no
dey automatically include am.

Choose and reorder optional tool for **Settings → Sidebar** or
**More → Customize sidebar**. The normal More menu contain only hidden tool and
the customization action.

Open Settings with `⌘,`. **General** dey save your preferred send shortcut,
optional default reply instruction, text size, reading width, launch behavior
and live reply following.
**Local models** include one explicit loopback-only server catalog finder;
**Cloud models** dey manage optional API route; **Usage & limits** go show
actual recorded usage and the optional local request cap.
**Privacy & access** link directly to plugin grant, paired device and schedule,
while **Data & backup** handle library location and recovery.
The menu bar panel offer quick workspace action, one safe model status summary,
recent usage, direct model setting wen setup or reconnection need am, and
Desktop Chip show/hide control.
Choose one custom accent color for **Settings → Appearance**, or import/export
one bounded, data-only `.chiptheme` file with light/dark contrast preview.
For **Menu bar & Chip**,
select the classic Pixel mascot, the full-bodied Plush Chip, or import up to
eight personal PNG/JPEG image into your local library. Existing Pixel selection
dey preserve. Personal image dey use gentle movement and status marker.

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="Original full-body Plush Chip for twelve activity pose" />
  <br /><sub>Plush Chip activity state from the native renderer.</sub>
</p>

Organize **Sections → Projects → chat** for the sidebar. Create one section,
then create or move project enter am; project wey no get section stay inside
the Sections area. Standalone chat fit belong directly to one section. Pinned
or archived chat take display priority. Removing one section never delete
e project, conversation, draft, folder link or permission policy.

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats wey show example request count, token and one optional rolling usage limit" />
  <br /><sub>Stats for dark mode, with synthetic example usage.</sub>
</p>

Stats include one accessible rolling activity chart for recorded attempt and
completed outcome, no be inferred provider account quota.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Native rolling usage activity chart wey show completed and other recorded attempt" />
  <br /><sub>Actual native usage activity with synthetic recorded attempt.</sub>
</p>

**Data &amp; backup → Optimize library storage** preview eligible old scheduled
result and intermediate artifact revision. Each category get separate
confirmation; current chat, artifact, project file, credential and backup for
elsewhere no get delete by this feature.

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Native library storage optimization review with exact eligible old scheduled result and artifact revision option" />
  <br /><sub>Actual local storage review with disposable synthetic record.</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="Searchable Chipmunk Settings with workspace, model, privacy and library category" />
  <br /><sub>Settings: common preference dey available for one place.</sub>
</p>

See the [workspace user guide](../../../docs/User-guide.md#workspace) for
control, shortcut, individual feature and limitation.

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="Unified local workspace search with synthetic document and task result" />
  <br /><sub>Workspace search dey run privately and e no dey use any model call.</sub>
</p>

**Chip personal notes:** optional, owner-written local preference per selected
provider. Review/edit the note and explicitly include am for one next Mac
reply; no automatic memory mining, cross-provider sharing or remote-device
grant.

### Team review for MiniChips

Use **Team review** for the MiniChips room to choose several independent
contributor and, optionally, one separate final synthesizer. Each of dem go
receive the same brief without dem dey influenced by earlier report; the
synthesizer then go combine the completed contribution and identify
disagreement or remaining verification. Review the recipient plan before you
send am, stop or resume unfinished work, and save one attributable task report
for Artifacts.
Local HTTP route fit explicitly run two or three independent request at a
time; the compatible server fit queue dem. Apple Intelligence dey use serial
execution. One partial batch never automatically rerun or synthesize incomplete
report. One retry go verify the original parallel route and profile.

Ordinary sequential handoff and private teammate conversation still dey
available. For structured team review, retry dey preserve original turn profile
and model. Wen role, instruction or resolved model of one unfinished teammate
change, restore that choice or start one new review.
Ordinary sequential handoff fit use current profile/model for unfinished work,
so inspect report attribution before you compare run.
[MiniChips workflow guide](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="MiniChips team room with three selected teammate, one independent review plan and one draft task" />
  <br /><sub>MiniChips review plan with synthetic task text and local model label.</sub>
</p>

### Coding wey get evidence

Try **Code** (⌘6) from one new chat. **Create practice project…** offer two
small Python challenge. Pick **Count pages**, review each file for one
temporary folder, then choose **Review guided repair**. Eleven records for page
of five should need three pages. Inspect the baseline make you see where the
original code lose one.

For your own trusted folder, open **More → Code → Guided coding task**.

1. Choose the project, relevant existing file and one supported named check.
2. Review the exact command and approve one baseline run.
3. Draft change or allow the local model to propose replacement using
   only your reviewed source snapshot and actual test-output excerpt.
4. Review each diff. For eligible Python proposal, **Test a copy…** lets you
   run one protected unittest inside the bundled restricted worker before you
   write. You fit return to the editor or explicitly apply the edit.
5. Separately approve the verification run. Inspect the real exit status and
   whether the runner report executed test. Zero matching test or one
   unconfirmed output count no be one verified named check. Wen e fail, up to
   three owner-controlled repair round dey available where evidence support
   am.

**Save checkpoint… → Minimal JSON** record file count and observed result
without command, path, log, goal or project text. **Preview receipt…** go show
the same summary wey the iPhone companion fit read offline. The export dey
describe one past run and e carry no authority to run, edit or pair.

Code-specific setting let you adjust font size, syntax color, the line number
gutter and default indentation without change project byte.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Native Code settings with font size, gutter, syntax and indentation control" />
  <br /><sub>Native Code editor preference, capture with synthetic source.</sub>
</p>

The native Code workspace include tab, syntax-colored source and one
working-copy editor with line number, Find, indentation and native undo/redo.
Saving the working copy go open one exact diff; e no go silently change the
project. One Guided task fit request one explicitly reviewed named test or one
eligible isolated Python observation before e present one repair.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Native Chipmunk Code workspace wey show guided task, file tab, syntax-colored source and explicit review control" />
  <br /><sub>Actual native Code workspace capture with disposable synthetic source.</sub>
</p>

Code also include exclusive creation of one reviewed source/text file under one
existing project folder, recognized diagnostic navigation, and journal-backed
multi-file recovery/undo wen saved file version still match.

The edit journal support exact-version recovery and undo of saved edit. Guided
task recovery save inspected goal/path/runner setup, bounded receipt and file
fingerprint; restoring one setup still need fresh source review and baseline.
No previous approval dey reuse. **Plan** request only reviewed candidate with
explicit source preview. **Git history** offer read-only local commit/branch
comparison and bounded, source-free copy summary; **Working changes** separately
support one reviewed index-only unstage and exact saved undo without change
disk file. **Project Search** give exact-version text/symbol navigation.

Nothing apply or retry merely wen one model suggest am. The check runner dey
use supported command preset, no be arbitrary model-generated shell command.
Project script execute with your account permission; run check only for trusted
project. Review change and test outcome yourself.

Gradle and Maven check need one compatible local JDK and executable runner or
supported project wrapper. Rust and Go check dey use offline dependency
setting; pytest need one installed runner and explicit root configuration.
.NET VSTest and build-only preset need one unambiguous root manifest and
previously restored dependency. Offline flag no be network sandbox; build code
and wrapper bootstrap keep the Mac account permission.

[Real-task coding guide](../../../docs/Coding-real-task-guide.md) ·
[Current roadmap and benchmark plan](../../../docs/ROADMAP-delivery-audit.md) · [Reproducible coding comparison fixture](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

The current implementation add **Subagents** for Code make one guided review of
explicitly selected source snapshot (up to six file, 48 KB). Choose 2–6
different reviewer role, inspect the source and the proposed call count, then
approve the bounded review. Each role receive independent context.
Apple Intelligence dey run serially; explicitly choose two- or three-contributor
wave for one compatible local HTTP route. The server fit queue request.
Optional synthesis dey run only wen all required contributor succeed. Stop the
review or save e attributed result for
Artifacts. Up to 24 scoped report get checkpoint for local with completed and
interrupted state, inspect/rename/delete and explicit Artifact export, never
automatic replay. Subagents no run test, edit file, invoke tool, send message
or perform external write. Local fixture test and one actual Apple on-device
reviewer/synthesis task verify the independent call and the artifact handoff.
Model finding still need human verification. Parallel review provide separate
stream and durable partial checkpoint, no be automatic retry or speed guarantee.
Dis no be autonomous coding or proof of OpenCode/Grok parity.

## Model options

| Model source | Setup | Where inference dey run |
| --- | --- | --- |
| Apple Intelligence | Select Apple Intelligence for the model picker wen e dey available. | Apple on-device system model for the Mac |
| Compatible local model | Connect one loopback OpenAI-compatible server (for example, oMLX, Ollama or LM Studio) and pick one model. | Your selected local server |
| OpenAI / Anthropic / Gemini / Grok API | Supply your own API key and review each proposed cloud request. Optionally remember the key for this Mac for Keychain; reconnect explicitly. | The selected external provider; charge fit apply |

Chipmunk get verified local oMLX/Qwen and Apple on-device workflow. Server,
model and tool compatibility depend on the runtime wey you select; the table no
imply say every model or configuration don get qualification.
Cloud request na optional am, and there no be automatic switch from local
inference go one paid route.
The optional Gemini and Grok text route and per-provider remembered-key
workflow verify through local synthetic transport, no be live paid account.
Chat subscription no automatically confer API access.

**Apple on-device usage:** Apple document
[no per-request inference charge](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/) for the local model, with no published fixed foreground message allowance. [System condition fit rate-limit work](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
One separate API key no required for Chipmunk built-in Apple route. E need
macOS 26 or above, one eligible Mac, Apple Intelligence wey enable and e
language asset wey ready. Context size, language support, model availability,
system resource and concurrency still impose limit. Dis no be unlimited context
or guaranteed uninterrupted generation, and Chipmunk no dey use Apple's
Private Cloud Compute route for this feature.

[Model setup, credential and billing details](../../../docs/User-guide.md#model-choices)

Open **More → Stats** (or `/stats`) to view count wey Chipmunk record, actual
token usage wen one provider report am, and one rolling request limit wey you
fit choose. Unknown provider quota or allowance renewal time still remain
unknown; changing the app cap no go change one external subscription, bill or
provider limit.

## Plugins

Extension dey use explicit project grant and service connection. Reviewed write
get separate permission from search and na one-use decision dem be.

| Integration | Workflow wey dey available |
| --- | --- |
| GitHub | Search issue/PR and review diff; reviewed issue creation and issue/PR comment through one authorized GitHub CLI connection. |
| Gmail | Search thread; review and create draft, or explicitly confirm one single-recipient email with one authorized manual token. |
| Slack | Search permitted message; review and post one standalone message to one existing, non-shared channel wey you belong to. |
| Linear | Search issue; review and create one issue for one authorized team. |
| Sentry | Search organization error; review and add one issue comment inside the connected organization. |
| Context7 | Look up library documentation and example. |
| Brave Search | Retrieve web result link and snippet. |

Read the [service table and connection guide](../../../docs/User-guide.md#plugins)
before you configure one account. Each write need one explicit project-level
grant, one existing owner-provided token with provider permission (or the
authorized GitHub CLI login), and one exact, one-time approval. Chipmunk no dey
request broader permission automatically. Search-only connection stay read-only;
Brave and Context7 get no write action. Bulk send, Slack DM/shared-channel
post, arbitrary API mutation, PR review submission and other undocumented write
no supported. Live provider-account qualification still na separate am.

One separate native **Plugins → On this Mac · Calendar & Reminders** adapter
support explicit OS authorization, bounded local agenda review and individually
approved event/reminder creation. E no dey edit/delete existing item or create
invitation. Selected calendar account fit sync externally; the OS permission
and live account behavior still need qualification. See the
[native agenda guide](../../../docs/User-guide.md#native-calendar-and-reminders).

For your own extension, open **Plugins → Manage custom plugins…** to register
one local loopback HTTP MCP server, discover e advertised tool, inspect the
full descriptor and exact JSON argument, and explicitly approve one call.
The local protocol path verify with one disposable echo server as well as
fixture test. E no be generic remote connector or automatic tool runner; custom
server must start by e owner, and e own action fit access other file or
network. No arbitrary header and no automatic tool call.

## Data, privacy and permission

- Local route dey use your selected host and local library. Cloud request and
  plugin search explicitly disclose dem destination.
- Link one project folder no give unrestricted model access. Review file
  content or selected excerpt before you submit am.
- Device Link bind for local; any remote access need your own private
  connection, one matched fingerprint, and one explicit device grant.
- Scheduled work dey run only wen Chipmunk open and e Mac dey available.
- Model output and tool result no dey treat as authorization or proof of one
  completed action.

### Carry one artifact go another library (qualification dey pending)

Use one artifact option menu to **Export portable artifact…**. Export the
current title, type and text; optionally include saved version or copied source
evidence. The separate `.chipartifact` copy no dey encrypted, so review the
selected field and destination. For Artifacts, select
**Transfer → Import portable artifact…**, review the preview and import am as
one new unlinked artifact. Dem never overwrite existing artifact, and the copy
no include project access, pin, local identity or provider credential.
Plain-text export still dey available for ordinary editor.

For one related document collection, choose **Transfer → Export artifact
packet…** and explicitly check 2–20 artifact. Review current text and
optionally include saved version, copied source note and relationship between
checked document; all three additional option off by default. The unencrypted
`.chippacket` (16 MB limit) contain no original local ID, tag, pin, project
grant or credential. **Transfer → Import artifact packet…** preview the
manifest and create all-new unfiled artifact, revision and source identity for
one single transaction. Only the relationship wey dem include remap between
these new copy. These workflow dey await final combined-candidate
qualification.

### Backup and restore one library

Use **Settings → Data & backup → Back up** to export one unencrypted
`.chipbackup` file. Restore am into one separate library; choose the library
for launch time, and review paused restored schedule before you enable am.
Keep backup file private and never share am as ordinary bug-report attachment.
[Backup, restore, and recovery instructions](../../../docs/User-guide.md#back-up-and-restore-a-library).

## Project status

Dem dey develop Chipmunk independently and currently qualify am as one local
Mac candidate. The implementation include native Swift component and the
preserved original Node/web prototype. The latest development pass include real
local coding fixture with actual test output and one bounded repair workflow.
No product-superiority or universal compatibility claim dey imply.

- [1.0.0 preview release notes](../../../docs/Release-notes-1.0.0.md)
- [Progress and verification record](../../../V1_PROGRESS.md)
- [Current scope and remaining qualification](../../../docs/Mac-roadmap-status.md)
- [Roadmap delivery audit and competitive benchmark plan](../../../docs/ROADMAP-delivery-audit.md)
- [Mac release and rollback guide](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Single-item Mac Link](../../../docs/Mac-Link.md)
- [Original Node prototype testing notes](../../../docs/User-guide.md#original-nodeweb-prototype)

Physical-device interoperability, live provider/account check, accessibility
and broader distribution still na open qualification step. For reproducible
finding, use the [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md).
Keep log sanitized and never include credential, private chat, or pairing code.

## Wetin make I start Chipmunk

I start Chipmunk after I dey run local model for my Mac Studio and connect to
am from my MacBook. The workflow need separate configuration, one tunnel and
one CLI, and I no fit reliably continue the same conversation for my phone. I
want one place for ordinary question, personal assistance and project without I
dey rebuild that setup each time. Chipmunk na my attempt to make those tool
feel like one workspace.

## Who did dis development

Dem make Claude Code contribution to Chipmunk using my locally hosted AI model.
Claude Code na the tool wey dem use to work with those model.

Donghui Kim set the product direction. AI contribution get acknowledgement
through co-author credit only wen Donghui explicitly request am. Co-author
credit no dey add by default. Development and verification dey document for the
[progress log](../../../V1_PROGRESS.md).

## License

[MIT](../../../LICENSE)

<sub>Dem translate dis document from the English source commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; the English document na e canonical. Dis translation dey still wait native speaker review am.</sub>

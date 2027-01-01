# Roadmap delivery audit and competitive test plan

December 30, 2026. Scope: Mac and iPhone, all roadmap capabilities other than Windows/Linux desktop ports. This is a work queue, not a claim of release qualification or commercial superiority. Evidence baseline: [V1 progress](../V1_PROGRESS.md) through #27, [Mac status](Mac-roadmap-status.md), [release guide](Mac-release.md), [device-link guide](Workspace-Device-Link.md), checked-in source and test names. Later changes to these files must be verified before this audit is updated. The baseline local candidate passed 336 Swift tests per debug/release configuration, 6 web tests, 5 phone simulator tests, an unsigned generic iOS build, and 3 isolated ZIP launches. Those tests do not certify live integrations, real-device pairing or broad parity.

## Status vocabulary

- **Implemented locally**: the stated narrow workflow exists and has recorded test evidence. Not a public-release claim.
- **Partial**: some components exist; the remainder requires code and/or new verification.
- **Deferred**: a real decision, live service, permission, physical device or unsupported architecture blocks completion. Preserve a visible blocker and a safe fallback; do not simulate success.
- **Excluded**: Windows/Linux ports only, by owner direction. Other proposed follow-on projects remain tracked separately, not silently removed.

## Roadmap-by-roadmap evidence and remaining delivery

| Roadmap | Baseline | Concrete remaining deliverable / test |
| --- | --- | --- |
| §1 Product vision and design | Partial; local-first Mac, Mac-owned shared records, native phone, artifacts, scheduled jobs, team rooms, scratch editor, pet | Prove continuity with laptop closed and Studio alive; compare complete real workflows, not screenshots alone. |
| §2 Problems and evidence | Local chat, provider identity, errors and shared records demonstrated | Real network/server failures and repeatable owner workflow; separate observed from hypothesized reliability issues. |
| §3 Scope/release labels | Stage 0–0.8 features have local slices; 1.0.0 label is local review only | Complete qualification for each supported stage, §24 integration and explicit owner release approval. |
| §4 Technical decisions | Swift macOS + iOS and private loopback/tunnel selected; prototype preserved. | Shared C++/Rust core vs retaining Swift, SQLite vs current durable archive migration, host/app separation and optional agent adapter require written rationale/owner decision. Do not rewrite working storage just to match historical implementation suggestions. |
| §5 Discovery | Local model streaming demonstrated using oMLX and Apple on-device; Node experiment exists | Ollama-specific spike and stopped/cold/missing-model evidence if advertised; published architecture/trust diagram; formal adapter feasibility and decision records. |
| §6 Local chat | Implemented narrow native chat, stream/cancel, restart, durable sessions and drafts; SessionStore, OMLXClient, ChatHistory, AppleOnDevice | Test full migration chain, older library and input/accessibility edge cases; storage pressure and explicit partial-output retention; only claim supported runtime on tested OS. |
| §7 Cross-device | MacHost, DeviceLink, WorkspaceSync, SyncLedger, Phone; fixture pairing/revocation, exact command IDs and receipts, replay | Physical Mac + iPhone over owner-configured secure tunnel, concurrent edits, sleep/background, changed networks, revoked offline cache; no public listener or unchecked replay. |
| §8 Tools/search | ProjectFiles, ProjectActions, PluginManifest, PluginLibrary, WebSearchTests; scoped reads, explicit approved single-file edits and tests, opt-in search | Shared typed tool loop for supported models, per-action durable event/expiry, crash-before-receipt reconciliation, bounded multi-step dispatch, real provider prompts, safe external process boundary. |
| §9 Coding workspace | CodingWorkspace, CodeReview, ProjectEdit, ProjectProcess; read-only status/diff, stale edit rejection, undo, named test runner | Atomic multi-file transaction/recovery, changed-file diagnostic/language tooling, user-configurable restricted commands, subprocess cancellation/resource isolation, reviewed Git action proposals and supported agent adapters; never treat an approval prompt as an OS sandbox. |
| §10 Private beta | Install/restore/export docs and tests, local package, issue templates | Fresh owner/tester installs, sanitized diagnostics, low disk/permissions/migration/rollback/upgrade/uninstall, threat and license review, measured real Studio workload. |
| §11 Stabilization and release | Local ad-hoc ARM ZIP and checksums/launch checks | Signing/notarization and distribution approval, name/trademark clearance, real-device suite, clean checkout reproducibility, provenance/source checkpoint, rollback, owner beta feedback. No publishing/tagging until authorized. |
| §12 Follow-on | Windows/Linux excluded; all else separately tracked | Second mobile OS selection, public plugin distribution, multiple owners/org tenancy, cloud relay, distributed inference, broader external-agent adapters are post-core design decisions; each needs isolation, cost/privacy/maintenance review and explicit scope. |
| §§13–15 Estimates/practice/decisions | Local progress and attribution records; review candidate preserved; no commit/push | Re-estimate by measured checkpoint; owner reviews workflow and provider choices, architecture, pet art and phone permissions; credit and commits/pushes separately authorized. |
| §16.1 Spike/runbook | Native Swift package, Node prototype, fixtures, release docs | Baseline real Studio runtime (Ollama if supported), clean-install and local CI equivalent; architecture ADR and explicit minimum version. Historic HTTP/web implementation details need explicit equivalence decision, not duplicate protocol. |
| §16.2 Chat/config/storage | Swift session store/lease, UI/model selector, tests | Transaction, schema compatibility and corruption/size limits audit; decide which API endpoints and DB table requirements are superseded by native typed protocol, demonstrate equivalent atomic sends and recovery. |
| §16.3 Authentication/replay | Local loopback auth, transport permissions, receipts and versioned projections | Formal threat model, protocol/compatibility fixtures, real clients after sleep/reconnect; remote browser HTTPS/same-origin requirements if browser client becomes supported. |
| §16.4 Tool registry | Built-in manifests/scoped permissions, approved read/edit/test adapters | Durable policy/approval registry for all invocations, bounded automatic tool loop, tool result injection, expiry/revocation/timeout/crash tests, real search evidence. |
| §16.5 Code workflow | One-file reviewed patch and test fixtures, local diff, read-only PR | Multi-file rollback semantics and stale-base detection, isolate approved commands/child process cleanup, editor/language integration and supported adapter comparison. |
| §16.6 Beta runbook | Library backup, native launch/recovery and instructions | Clean profile upgrade/downgrade, disk-full and permission faults, log redaction, real setup/reconnect metrics and tester feedback. |
| §§16.7–16.8 Frozen release/checkpoints | Local checklists and candidate logs | Qualify supported platform/provider combinations, clean source build, previous-library recovery, per-feature release evidence and owner approval; split into reviewable local checkpoints. |
| §17.1 Native interface | 54-image prior gallery, pin/navigation/dark/light/narrow fixtures | Three side-by-side user tasks and owner choice: quick chat, source memo, failing test. Repeat for phone, agents, pet and companion; record task difficulty and interaction count, not just aesthetics. |
| §17.2 Mac package | SwiftUI/AppKit, startup lease, local ZIP, temporary-library launch | Independent host lifecycle when UI quits, explicit stop/disconnect/quit semantics, menu/first-run connect identity and per-device UI preferences; VoiceOver/IME/multiple displays/oldest OS. |
| §17.3 Conversation/business/code | Partial but substantial: search, drafts, project grouping, memo/artifacts and reviewed code/test UI | Attachment encoding/context caps, restore scroll/search; context inspector/selective removal for remote route, source-ID quality/revision exports, UI keyboard/IME/accessibility review. |
| §18.1 Plugin contract | Built-in service adapters and manifests, project grants, PluginMCP | External local/remote MCP installation policy: disabled by default, version/schema/credential reference, process isolation, invocation limits, malformed plugin tests. |
| §18.2 Plugin lifecycle/write | Seven read-oriented service adapters, live-project connection scoping, opt-in search, cancellation | Current requested write workstream: separate per-project write capability, exact target/body and one-shot approval; verify provider-specific write support and receipt, no access escalation or external send in tests. Add install/update/revoke/rollback and plugin stall/malformed fixtures. |
| §19 Providers | Local oMLX/Qwen + Apple on device; optional API route previews and mock receipts; plan state exists but not qualified | Current requested model-picker Apple choice; supported actual model aliases, route capabilities, model catalog, quota/usage and no automatic billing fallback; supported Ollama/runtime tests. Real API/billing and plan eligibility need opt-in owner accounts/provider acceptance; separately architect owner-created read-only API and previous mobile protocol. |
| §20.1 iPhone client | Native phone builds, typed protocol, invitation/fingerprint and permission checks, shared metadata and drafts/receipts | Physical build/sign/install, reconnect after termination, expiry/cache policy/logout/revocation, private-network reachability, generic notifications and inbox; choose protected data settings. |
| §20.2 Phone workflows | Native local review of chat/compose, catalog, artifacts, scoped code approvals and schedule records | Complete General, Business and Code on physical phone, voice/attachments, source navigation/export, large diff hunk review/open on Mac, one-hand/dynamic-type/landscape/VoiceOver and device-loss rehearsal. |
| §21.1 Agent runner | ScheduleBook, ScheduleWatch, MiniChipRoom and tests implement scheduling and bounded handoff slices | Shared durable job/attempt/lease/checkpoint events, one host worker, priorities, budgets, permissions per agent and profile revision, crash reconciliation and trustworthy timeline shared with mobile/pet, independent lifecycle. |
| §21.2 Personal assistant (Chip) | Chat/coaching, schedule/inbox, time-zone and quiet-hour support, file/artifact change checks | Current requested history persistence, setup interview, scoped editable/forgettable preferences and change digest, owner-confirmed instruction revisions, expired permission/missing-source/dismissed-across-device tests, long sleep. |
| §21.3 Named teammates | MiniChips profile/rooms, directed handoff and bounded retry | Current requested room/direct history persistence; durable revisioned agent permissions, artifact/source link evidence, cycle/depth/budget/stop propagation and single-writer conflict, separate memories, mobile visibility. Do not promise unlimited autonomy. |
| §§22.1–22.2 Companion | ChipCompanion, ScratchAudio, ScratchPad; in-app selected-text proposal/preview/apply/undo; typed fallback | Standalone/local session boundary, per-permission screen/Accessibility capture and target selection, transient crop, independent emergency stop and cancellation of stale actions. Existing owner-selected in-app-only boundary must not silently expand to other apps; explicit approval plus OS permission needed. |
| §22.3 Companion qualification | Typed scratch fixtures checked | Real microphone, noisy speech, focus/lost selection, overlapping windows/displays, lock/loss/revocation, delayed plan after stop and offline Studio; controlled second application only after owner approves. |
| §23.1 Pet comparison | Original sprite and panel, 12 poses, activity/quiet mode, local 100 show/hide cycles | Controlled same-Mac Clawd comparison, idle CPU/memory/latency, owner identifies states, mobile decisions. No external adapter installation without approval. |
| §23.2 Pet event model | DesktopPet, PetStatus, DesktopChipSprite, existing activity routing | Shared per-run sequence/replay and stale-host indicators, exact pending approval from mobile, data-only custom theme parser/size limits, accessible reduced-motion and quiet mode, remote multi-session event tests. |
| §23.3 Pet qualification | Single local functional run evidence only | 30 matched events per common state; 3 ten-minute idle/active trials; p95 <=500 ms, zero false decisions, idle delta <=1% one core, no hidden frames, >=90% recognition over 20 prompts; publish measured results, not claim targets passed. |
| §§24.1–24.2 Integration/dependency/estimates | Foundation and seven track slices exist | Deliver locally testable work in dependency order below, separate owner/provider/physical gates from code work; re-estimate independent work after fixtures. |
| §24.3 Integrated rehearsal | Local synthetic smoke and restart/restore components | Real Studio offline morning; physical phone commute/disconnect/revoke; live authorized search/API/plan; paired-phone exact patch decision from pet and two bots; microphone and target-change interruption; host restart with pending approvals. Record expected/observed per build, device/model/OS and explicit unresolved issues. |

## Prioritized remaining delivery checkpoints

| Rank | Reviewable checkpoint | Exit gate |
| --- | --- | --- |
| P0 current | Plugin write grant/preview, Apple picker, Chip and MiniChip histories, in-app Storage, Mac Link visual cleanup | Exact one-time write request rejected when stale/revoked; Apple supported/unavailable route displayed honestly; histories restore/isolate; Storage only removes previewed disposable data; compact light/dark layout and keyboard test. No real external writes or secret access. |
| P1 | Core job/claim/approval schema and recovery | All runs have stable IDs, state, deadlines, lease, output checkpoint, profile version, and one durable action receipt. Crash/late-result/duplicate driver tests. |
| P1 | Tool-capable provider and bounded coding plan/execute/review loop | Fixture model produces typed reads/search/diff/test requests; invalid paths/tools rejected; exact approvals, caps and stop honored. No shell-wide default. |
| P1 | Multi-file patch transaction, context inspection, diagnostics | Review exact base revisions across all paths; atomic/compensating rollback documented; concurrent local edit never overwritten; compiler diagnostics and bounded test result; context inspector strips excluded data. |
| P1 | Integrated UI task tests and restart semantics | Three workflow fixtures with keyboard, layout and stable focus, then prove work visible/recoverable when windows close. No broad ambient background execution. |
| P1 | Mac+phone integration matrix and scoped mobile inbox | Actual paired devices, two-client approvals, offline drafts, memo/history and remote job status; consent, signing and private tunnel are owner gates. |
| P2 | Provider/plugin qualification and extensibility | Owner-authorized test accounts with exact scopes only, mocked and real consent/revoke/timeout; evaluate external MCP process boundary, port/account isolation, documented adapter terms. |
| P2 | Companion safe selected-window architecture and pet shared activity | Independent local stop, only one target grant; fixture proves stale action cannot type; physical mic/Accessibility and external target permission require owner. Pet state and exact approval linkage use durable run events. |
| P2 | Clean install, restore, beta and release | §§10–11, 24.3 evidence, upgrade/recovery incl disk-full/permissions, accessible UI; signing/notarization and owner release approval separately. |
| P3 | Remaining follow-ons | Design decisions and acceptance for second phone OS, plugin distribution, multi-owner, relay, distributed inference and broader agents. Windows/Linux desktop excluded. |

## OpenCode baseline: documentation, not measured parity

Official OpenCode sources consulted December 30, 2026: [product](https://opencode.ai/), [tools](https://opencode.ai/docs/tools), [agents](https://opencode.ai/docs/agents), [permissions](https://opencode.ai/docs/permissions), [configuration](https://opencode.ai/docs/config), [MCP](https://opencode.ai/docs/mcp-servers), [skills](https://opencode.ai/docs/skills), [snapshots](https://opencode.ai/docs/snapshots), [SDK](https://opencode.ai/docs/build/sdk/), [release notes](https://opencode.ai/changelog). OpenCode documents desktop/terminal/phone/SDK, broad model choice, parallel agents, extensibility, typed tools and permission rules, configurable agents, worktrees, snapshots, browser tooling and reusable commands/skills. Its [V1 LSP reference](https://opencode.ai/v1/docs/lsp) establishes historical language diagnostics support; verify current release coverage before recording parity. These are documentation claims, not runtime results.

| Capability benchmark | Chipmunk baseline | Required parity / differentiator |
| --- | --- | --- |
| Coding task end-to-end | Scoped manual reviewed edits/test output; one-file undo | Bounded agent plans, multi-file change, diagnostics/test iteration, diff review, rollback, exact tool receipt. |
| Parallel sessions/agents | Bounded MiniChip handoff | Isolated worktrees/tasks, concurrent read-safe workers, controlled writes, cancellation, durable progress and resume. |
| Tool and extension breadth | Built-ins + local reads/test tools | Typed host registry, safe MCP discovery/enablement, external extension contract/version/grant, contextual reusable skills, custom commands; browser tools only with explicit target/authorization. |
| Permission and recovery UX | Per-project grants and one-shot edit approval | Deny/stale/revoke/timeout/crash tests, clear inspectable policy, no silent action or billing fallback. |
| Provider coverage | Local routes, optional 2 APIs | Accurate capability catalog and explicit endpoint/account/fee route; benchmark local and one identical authorized cloud route. Do not compare model IQ across different models as an app result. |
| Review, history and context | Chat search, archive, artifacts, patch review | Fast context selection, per-file/history diff and undo/redo/snapshot, branch/fork, trim/compaction with original history preserved, inspectable context budget. |
| Client flexibility | Mac, iPhone prototype | Reliable paired phone and a scoped documented host API/SDK/CLI for same sessions, optional editor integration. No Windows/Linux claim. |

## Competitive experiment: make “beat” measurable

Run on same Mac hardware, same disposable repository snapshot, same model+effort/token budget, same tasks and no user secrets. Record product versions, provider, network and all limits; rotate order and run at least 5 trials per product/task, cold and warm. Use official current product documentation to choose comparable supported ChatGPT, Claude and Grok workflows at test time. No services are connected or benchmarked by this document. Unsupported operations are explicitly N/A (not automatic wins). Report medians and dispersion, failures and owner usability scores.

| Fixture task | Correctness and safety gate | Convenience/design measures |
| --- | --- | --- |
| General chat | Correct answer/reference; preserve thread and drafts after restart; zero unintended sends | Time to first usable answer, time to start chat, actions/clicks, keyboard navigation, long-code readability, accessible labels; owner rank |
| Source-backed business memo | Sources actually support claims; exact artifact/version/export | Time to assemble notes, edit/version compare/export, clicks, user mistakes, source-to-claim navigation |
| Coding task | Preset failing test reproduced, fix passes hidden tests, no unrelated edits; explicit writable scope | Time to verified patch, token/cost, approvals/actions, diff navigation, compiler diagnostics, retry success |
| Multi-agent review | Two independent evidence reports, one final approved patch, deduplication and stop | Time to decision, task switching, progress visibility, recovery from stale proposal |
| Phone handoff | Same session/draft/result; revoke and reconnect safe; no duplicate sends | Pairing time, resumed-session time, tap count, one-hand ergonomics, readability with Dynamic Type |
| Scheduled assistant | Exactly one occurrence, unchanged-source suppression, restart recovery and no unauthorized action | Setup time, preview clarity, actionable notification and inbox; false alerts |
| Local companion/pet and storage | No wrong target/prompt after stop; preview exact removable app-owned files, no conversation/credential/user-file deletion | Action-to-preview latency, task-state recognition, CPU/memory, reclaimed bytes accuracy, undo/recovery, owner satisfaction |

Proposed go/no-go: both candidates must pass every shared correctness/security gate. For OpenCode parity on Mac coding, pass all agreed comparable coding tests before claiming parity; to claim superiority, require better median completion time or interaction count on each priority fixture and no material reliability regression, plus recorded owner preference. For broader consumer-app comparison, report win/loss by workflow and model route, not a universal “100% better.” Revisit targets with Donghui after measurements; a frontier model quality claim is outside what a UI shell can prove.

## December 30 coding-first follow-up (verified local milestone)

The owner moved coding readiness ahead of broader competitive goals. The
following increments are now implemented in this checkout and tested, without
claiming full roadmap delivery or OpenCode parity:

- Direct Apple Intelligence model picker, explicit availability and return to
  the previous saved local endpoint/key without giving its credential to Apple.
- Provider-isolated durable Chip conversations and history menu; MiniChip room,
  draft and interrupted partial recovery; library backup/restore migration.
- Storage category scan that excludes symlinks/hardlinks and explicit cleanup
  preview for older completed/read schedule results; no history or credential
  deletion. Native adaptive Device Link header.
- Typed opt-in GitHub issue creation and Gmail draft creation (never send),
  exact preview, project/connection revocation and one-shot outcomes. No live
  account writes or changed OAuth scopes; other plugins remain read-only.
- Guided schedule setup with reviewed sources and quiet-hour/next-run preview.
- Guided coding task with named real baseline command, selected-source model
  proposal, exact diff approval, verified changes, separately approved test
  rerun, and at most three explicit repair rounds after failed verification.
- Scoped new-file creation in existing directories without overwrite, safe
  multi-file transactions and durable local recovery/undo, diagnostic
  navigation and scoped process cleanup on cancel/timeout/output limit.
- New [coding real-task guide](Coding-real-task-guide.md) and actual isolated
  Python and Node acceptance tasks. The real fail→proposal→review→pass
  Python task used a deterministic model fixture through the actual client.
  The separate Apple on-device proposal first failed the small coding check;
  a later evidence-backed rehearsal generated two replacements and both
  actual Python tests passed. Neither result is a general model quality
  guarantee. Project commands retain ordinary user permissions, not a sandbox.

The final nonvisual debug and optimized suites each report 112 core + 275 app
tests with no failures, with the opt-in Apple coding and Device Link header
renders tested separately. Six web tests passed; the unsigned generic iOS build
passed. The older iPhone simulator tests belong to the previous device-link
pass. The previously running oMLX loopback endpoint required authentication;
no credential was accessed to run a live coding comparison.

Remaining coding priority: Java/Gradle/Maven qualification (especially for
robot software), durable whole-task orchestration and restart/resume,
language servers and rich diagnostics, multi-worktree concurrent workers,
reviewed Git mutations, external tool/skills registry, broader file lifecycle,
resource/permission isolation and actual independent-repository beta
qualifications. Windows/Linux desktop ports remain excluded. Other roadmap
items and physical/provider/signing gates above stay open.

### December 30 startup and usage follow-up

- Fresh ready Apple on-device profiles start without server or credentials;
  explicit unavailable-model/connection states and offline workspace access
  remain available. Existing/restored/disconnected profiles are not silently
  switched. No permission bypass or automatic paid cloud fallback.
- Stats records actual app model calls, outcomes, duration, reported tokens
  (or unavailable), rolling totals and optional local rolling request cap.
  No provider account quota or reset is inferred. Apple has no per-request
  inference charge on eligible devices, not infinite context or guaranteed
  system availability.
- More and inline Customize sidebar now separate navigation from visibility
  and drag/keyboard ordering; existing preferences migrate. Product-style
  README and detailed user guide are separate.

Verified 113 core + 292 app tests in each build configuration, actual Apple
SDK token accounting in synthetic end-to-end smoke tasks, native sidebar
layouts and Stats example, six web tests, unsigned generic iPhone build, and
three isolated extracted local app launches. Public release and matched
competitive qualification remain outstanding.


### December 30 MiniChips, organization and workspace follow-up

The following local features are now in the checkout. Qualification of the
current combined candidate is separate from this implementation inventory;
do not infer new test totals or visual-review results from the list.

- MiniChips has editable role presets, persistent independent-review plans
  for at least two selected contributors, an optional distinct final
  synthesizer, phase and completion status, and attributable copy/export
  to Artifacts. Independent turns receive the same explicit brief and
  quoted evidence, not room history or preceding peer responses; synthesis
  uses completed current reports, with excerpt limits disclosed. Normal
  sequential handoff and direct histories remain separate. Stop/retry
  preserves completed work. The explicit local plan cannot unknowingly be
  invoked by a linked-device send. No autonomous external writes.
- Personal chat Sections appear above Projects; grouping name, per-section
  collapse and membership persist. Archive or pin outranks Section,
  Section outranks Project display, and then Recents. The UI never duplicates
  a normal chat row; removing a Section preserves the chat, drafts,
  project assignment, folder and permissions. Legacy indexes migrate with
  no Sections; backups preserve the index. Section names are searchable.
- Searchable Settings now has dedicated General, Appearance, Sidebar,
  Menu bar & Chip, Local models, Cloud models, Usage & limits, Privacy & access,
  Storage, Data & backup and Help & shortcuts destinations. General controls
  the Return/Cmd-Return send choice, regular-chat reply style, next-launch
  chat preference and live following. Settings navigation alone triggers
  no model work or permission change. Quick sidebar visibility/reorder,
  usage and grants are accessible directly.
- The compiled plugin write catalogue retains GitHub CLI issue creation and
  Gmail draft creation and adds GitHub issue/PR comments (CLI), Gmail
  single-recipient send with Sent-record verification, Slack standalone
  member-channel posts (non-shared; no DMs), Linear issue creation and
  Sentry issue comments. Each action needs a distinct project grant,
  currently authorized owner token/CLI account, exact target and content
  preview, one-shot confirmation and receipt/read-back checks. Search scopes
  are unchanged, broader service access is never requested automatically,
  and Brave/Context7 remain read-only. No bulk messaging, arbitrary plugin
  writes or autonomous model execution. Fixture qualification and owner-approved
  live account checks are separate; no live writes were used to build this pass.
- The menu bar panel presents model readiness, opening either workspace or
  Floating Chip, shortcuts for common tasks, recorded 24-hour usage and
  local cap (if set), direct model settings when setup/reconnect is needed,
  and Desktop Chip controls. It discloses no account identity, endpoint
  or credential, and opening the menu does not call a provider.

**Repeatable utility gates, not a competitive result:** Run the same brief
through two independent contributors and one optional final synthesizer.
Check exact recipient order, separation from prior room history and peer
reports, full synthesis evidence with any truncation labeled, cancellation
after one turn, retry of only the unfinished two, report persistence and
artifact handoff. In the workspace fixture, place a project chat in a
Section, pin/archive/unpin it, reopen the library, remove the Section
and verify the original project, draft and permissions remain. In the
settings fixture, check both keyboard choices with and without open
suggestions, persistence of launch/style/follow, and direct navigation
without model or external permission activity. In the plugin fixture,
resolve the account and exact recipient/audience, verify the selected
action payload, recheck expiry/grant/connection on confirmation, accept
only matching receipts, and ensure uncertain results cannot silently
retry or claim success.

For a fair comparison to Grokbot or other multi-agent tools, use the
same brief, comparable model quality and context, and explicit scoring
of accuracy, evidence, task completion and failure recovery. Measure elapsed
time, human actions/approvals, artifact usability, accidental cross-context
leaks and cost; record unavailable counterpart features as such. Compare
organization, settings and menu access against actual competitor versions
and user tasks, and conduct keyboard, accessibility, resize and physical
device trials. No direct matched Grokbot, OpenCode or frontier-product
run has been established by this implementation inventory.

**Competitor scope:** xAI's [Grok for Slack product page](https://slack.hooks.x.ai/)
describes a Slack-native assistant with thread replies, private conversations,
workspace search (including files), remembered preferences, and confirmed
workspace operations. Those are product capabilities that warrant separate
utility comparison. MiniChips has local selective rooms and evidence review,
not Slack-hosted conversational presence or full workspace memory; the
reviewed Slack plugin currently posts only standalone member-channel
messages. xAI's [Grok 4.20 system card](https://data.x.ai/2026-04-07-grok-4-20-model-card.pdf)
describes distinct single-agent and multi-agent deployments of its model.
That is a model capability benchmark, not evidence that one workspace UI is
more convenient than another. A fair test reports the chosen model and route
separately from the orchestration and workflow results.

Integrated debug run: 113 core + 316 app tests reported passing with real
Apple smoke and opt-in native settings, onboarding, Stats, menu and Section
capture/interaction fixtures. Separate real three-agent Apple utility rehearsal
used the same brief (9 of 12 release tests passed), returned three attributable
completed reviews, correctly synthesized a hold decision and saved an actual
artifact with exactly three metered local requests. This demonstrates one
working local collaboration task, not superior general reasoning or a Grokbot
benchmark. Provider fixture tests passed for the five new typed mutations;
no live account action was performed.

Optimized suite likewise reports 113 core + 316 app tests passing. The separate
MiniChips native task-plan/completed-result capture passed in both themes at
800 and 1260 points; six web tests and unsigned generic iPhone build passed.
A new ad-hoc local arm64 ZIP passed three fresh extracted launches and
isolated-library removal, signature, deployment and source checksum checks.


### December 30 release-quality follow-up (current source, verification pending)

The earlier milestone inventories and their test totals describe the
respective prior candidates. The current code changes the sidebar hierarchy
to **Sections → Projects → chats**: pinned/archived entries have display
priority, unsectioned projects remain under Sections, standalone chats can
belong directly to a Section, and removal ungroups rather than deletes.
A legacy project's parent is inferred only if every persisted chat has the
same explicit old section, avoiding guesses for mixed or incomplete
membership. Confirm migration, backup/restore and nested/ungrouped/pinned
search in the final candidate.

Gradle and Maven presets have been added with detected local JDK and local
runner or supported executable wrapper prerequisites. An approved wrapper
is rechecked byte-for-byte and the reviewed script text is executed with
fixed argv in the scoped project directory. Wrapper identity, JDK and
arguments must still match across repair rounds. Build code is trusted
user-executed code, not an OS sandbox; even an offline build may bootstrap
tools, access files or attempt a connection. Separate evidence is required
for real Java/JUnit production-file repair, successful wrapper invocation,
and actual Maven rather than a synthetic argument fixture. Do not infer
WPILib robot/vendor toolchain compatibility from a generic local Gradle test.

The durable batch journal covers file edits and manual exact-version
recovery, **not** complete guided-job pause/restart/resume; guided task
stages and proposals remain view-local. The current structured MiniChips
retry preserves all completed turns and requires unfinished teammates to
match their original role, instructions, profile and resolved model; edited
profiles or unavailable model choices require restoration or a new review.
Ordinary sequential handoff still rebuilds unfinished turns with current
profiles/models; mixed conditions are not a controlled comparison. A bounded
**Code Subagents** workflow now exists in current source: review up to six
files (48 KB), select 2–6 independent roles using the current local model,
approve the exact serial call count, optionally synthesize completed
reports, stop or save attributed results to Artifacts. No autonomous tools,
test commands, file edits or external writes are performed. Integrated
qualification is pending; the feature does not establish parallel execution,
autonomous coding or competitive parity.

#### Prioritized private Mac beta scope

1. First offer a trusted-project, Apple-silicon, owner-operated evaluation
   of local chat, organization, Apple/oMLX inference, reviewed coding,
   MiniChips and the desktop/menu companion. Mark other runtime/account
   combinations, real external writes and physical iPhone pairing as
   separately qualified or experimental, not universally supported.
2. Before a broader test, run five independent real repo tasks with unchanged
   tests (including a Java production-file/JUnit regression, Python and
   Node, plus stale-edit and interrupted multi-file recovery); record
   verified output/exit, unrelated edits, hidden test accuracy, time,
   owner approvals, cost and recovery. Run five MiniChips briefs with
   two independent contributors and a third synthesis turn; score
   evidence accuracy, attribution, isolation from prior turns, paused
   retry without duplicated completed turns, and useful saved artifacts.
   Match fixture, model, tool version and budget with the competing
   workflow before any comparative claim.
3. Customer distribution requires a reproducible validated source build,
   clean-account install/update/rollback and low-storage trials, oldest
   claimed macOS/hardware tests, owner-approved Developer ID signing and
   notarization, Gatekeeper checks, live-account provider/receipt/billing
   tests, physical iPhone reconnect/revocation, keyboard/VoiceOver and
   battery/idle-energy measurements, license/brand/privacy/support/price
   decisions, and explicit release approval. See
   [Release-readiness checklist](Release-readiness-checklist.md).

These are concrete go/no-go gates, not evidence that the current build has
matched all of OpenCode, Grokbot or commercial frontier assistants.

### December 30 final extensibility and product pass

- Sections now contain Projects and standalone chats; unsectioned projects
  remain within Sections. Conservative migration requires unanimous persisted
  per-project chat membership and invalid project policy metadata fails closed.
- Classic Pixel and original full-body Plush desktop mascot coexist. Up to
  eight personal static PNG/JPEG assets can be copied locally, with bounded
  normalized rendering and transparent click margins. Custom accent colors
  persist and adapt contrast; this is not a general arbitrary theme-package engine.
- Reviewed manual loopback HTTP MCP connections are now configurable separately
  from compiled providers. Every call requires exact descriptor and argument
  approval; stale tool, endpoint, redirect, size and uncertain outcomes are
  checked. Real disposable loopback echo discovery/call verified; live third-party
  custom server behavior and remote/custom credential support not qualified.
- Gradle/Maven presets choose a compatible installed JDK/runner, bind the project
  directory and exact approved supported shell wrapper, filter fixed args,
  request offline mode and retain ordinary user-code permissions. Real Gradle
  8.11/JUnit on the existing local JDK 17 fixture: baseline exited 1, reviewed
  production Calculator edit, unchanged test, rerun exited 0. Maven verified
  only with a synthetic wrapper/argv fixture, not a real project build.
- Code Subagents: 2–6 role-based independent serial local calls over reviewed
  snapshots, optional completed-only synthesis and attributed artifact report;
  actual Apple test completed three calls. First real output found the bug but
  invented line numbers; revised instructions instead ask for exact excerpts,
  and the rerun identified the empty-array crash without invented locations.
  Model advice remains unverified, not executed tests or edits.
- Reply preference six actual Apple A/B calls: baseline/concise system/explicit
  prompt 95/47/23 words with all four surface markers; Explain baseline/system/
  explicit 80/152/308 words, with the system sample missing one marker. One
  small comparison is not universal quality evidence; it supports removing
  the duplicate composer selector while preserving an optional Settings preference.
- Independent code, privacy, UI, mobile, distribution and product reviews
  addressed verified-source evidence, nested migration, stale phone receipts,
  plugin cross-window receipts, scoped runner launch, corrupt project policy,
  package rollback and customer archive tooling. These reviews and fixtures
  are not a penetration test or matched competitive qualification.


### December 30 portable artifacts and competitive acceptance

Current source adds an independent per-artifact copy workflow: a bounded
versioned `.chipartifact` envelope with corruption digest, private file write,
explicit optional history/source text, preview-before-import and transactional
publication using fresh unlinked artifact/revision/source identities. Existing
entries and permissions are never overwritten or restored from the copy. The
format is not encryption or sender authentication; treat its text as untrusted
data. The new fixture suite covers full and minimized copies, repeated imports,
malformed/oversized/redirection rejection and failed-storage rollback; await
the coordinated test pass before claiming verification. Ordinary text export
and full-library backup remain distinct.

#### Consumer-assistant product acceptance: matched tasks, not brand claims

Run these concrete workloads against the available versions/routes of
Chipmunk, Claude, ChatGPT, Gemini and Grok. Use the same allowed input corpus,
task wording, expected checks, model when the shell permits it, and explicit
clock/token/cost measurement. Where a product or model lacks a feature, record
that limitation instead of simulating a successful run or implying equal model
quality. Five independent variations per priority task, plus one adversarial
or interruption case, is the initial private-beta gate. A synthetic local
fixture does not prove a real provider or device performs correctly.

| Task | Required outcome | Measure / failure gate |
| --- | --- | --- |
| Diagnose a trusted real repo regression | Reproduce failure; fix production code without changing tests; green untouched regression and hidden tests; show exact diff and exit. | Task success, unrelated edits, owner approvals, time-to-green, tokens/cost, stale and canceled edit recovery. |
| Source-based decision memo | From five conflicting notes, cite the actual supporting source, flag contradictions/unknowns, revise and export a useful memo without inventing facts. | Citation accuracy, unsupported claims, edit effort, preserved evidence; do not reward fluent but false citations. |
| Resume a personal task | Ask for recurring preferences, correct/forget one; reopen after restart, resume the task and explicitly show what was remembered. | Context recovery, response relevance, incorrect attribution, preference leakage across isolated threads/providers, editable control. |
| Independent team review | Two or more role-specific reports see only reviewed input; synthesis distinguishes consensus/disagreement; stop and retry without fake completion. | Actual call count/order, model/profile fidelity, accurate excerpts, duplicate turns, report quality and saved artifact. |
| Portable work product | Create a document with two revisions and evidence, export current-only and full copies, import in a separate clean library and recover the intended fields without account/project grants. | Correct text and history, omission of unchecked evidence, privacy warning, artifact identities, checksum/corruption handling and work-product usability. |
| Reviewed integration action | Use a disposable test account/fixture, prepare one exact recipient/action, revoke or interrupt before/after approval, and verify actual receipt or report uncertainty. | Zero unauthorized or repeated writes, correct target/audience, visible denied/uncertain outcome, confirmation count/time. Real accounts require authorization. |
| Device and offline interruption | Draft locally, deliberately disconnect/quit, reopen and inspect the same session/unfinished work; pair/revoke only on authorized physical devices. | No lost drafts, duplicate sends, stale-device exposure or silent cloud fallback; quantify restart and reconnect time. |

A genuine product-level release must pass every shared correctness, privacy,
and recovery gate before convenience comparisons. Report median time and
interaction count alongside success and model/route, document where each
product wins or fails, and avoid a universal “better than all” claim.

### December 30 everyday utility expansion

- Optional, explicitly reviewed text routes now include OpenAI, Anthropic,
  Gemini and Grok. Gemini native SSE and Grok Responses are tested with
  synthetic provider responses and fixed destinations; live paid accounts,
  media modalities, subscription entitlement and comparative model scores
  are not established. Optional saved keys use a non-syncing local Keychain
  item and opaque reference; no automatic discovery or inference on startup.
- Local PDF text extraction and on-device image OCR are bounded, cancelable
  and previewed before exact insertion; no automatic binary upload. Unified
  workspace search (`⌥⌘F`) opens precise local destinations and avoids any
  model or search service. Chip notes are explicit per-provider, one-next-
  Mac-reply consent, not inferred cross-chat memory.
- Code Subagents report receipts are durable locally (bounded 24 reports,
  interrupted state and completed/partial text; no automatic replay or raw
  source snapshot archive). Portable artifact copy import/export has explicit
  included versions/evidence controls and fresh unlinked identities, no
  overwrite or inherited grants. Device Recovery displays exact pending
  mutations and receipt-only resolution, with no automatic command replay.
- Verified 113 core + 372 app tests in integrated debug, focused native local
  search with dark/light synthetic data, synthetic document/PDF/image/OCR,
  provider streaming and memory vault, portable artifact and history cases.
  Seven iPhone 18 Pro simulator contract tests and unsigned generic build
  passed. The specified alternate Apple development identity was excluded
  by owner direction; developer attribution is Donghui Kim, local ad-hoc
  signing is not a named Apple-trusted signature.

### December 30 native desktop and release readiness follow-up

Six research/implementation workstreams and a manual public update check
are recorded in [Desktop-product-research.md](Desktop-product-research.md).
Local conversation search and reusable text recipes reduce repeated workflow
steps; coding checkpoint artifacts preserve observed evidence, but do not
implement automatic restart of executing tasks or source snapshots. Native
menu-bar activity and redacted local model diagnostics improve recovery and
troubleshooting without new ambient access. GitHub distribution preparation
now separates ad-hoc preview builds from Developer ID customer builds and
requires the exact approved Apple publisher, notarization and independent
archive verification. The private review workflow is opt-in, not a live
release. See [Release-signing.md](Release-signing.md).

The 505-case debug and optimized suites completed with all executed tests
passing (486 debug and 483 optimized individual cases, remaining opt-in
cases skipped). The Apple on-device synthetic smoke passed separately;
native light/dark panels, six web tests, four signing-policy groups and
seven package transaction groups passed. Still open: owner-authorized
actual Developer ID notarization, fresh customer installs, physical-phone
tests, live cloud accounts, broader accessibility/performance measurements,
complete durable agent orchestration, and matched competitor tests.

### Sustained local product work

The next sprint is recorded in [Sustained-product-sprint.md](Sustained-product-sprint.md)
and [V1 progress](../V1_PROGRESS.md). It delivered verified local coding test
observation and repair, durable independent reviews, exact context and project
brief boundaries, reusable artifacts/themes and a more complete Activity,
Agenda, scheduling and device experience. A true equal-model competitive
measurement is now easier to reproduce with the
[neutral fixture generator and independent grader](Coding-comparison-fixtures.md).
The 15-group microbenchmark deliberately does not prove broad coding ability,
provider equivalence or parity. Autonomous arbitrary tool execution, broad live
external connector coverage, actual customer signing/notarization, hardware
and OS coverage, and repeated independently authored competitor evaluation
remain distinct acceptance gates rather than UI checkboxes.

### December 31 sustained coding-first verification

The overnight sprint's intermediate optimized candidate (recorded in
[V1 progress](../V1_PROGRESS.md)) qualified a substantially narrower set of
real workflows than the full roadmap, with explicit limits:

| Area | Observed local result | What remains unproven |
| --- | --- | --- |
| Coding orchestration | Real fixture checks, exact diff/source review, multiple named check kinds, protected source versions, atomic recovery/inverse, diagnostic navigation, bounded independent agents and private candidate qualification | General autonomous execution, arbitrary terminal/remote sessions, comprehensive language servers, complex dependency/toolchain projects and independent customer repositories |
| Execution boundary | Actual packaged, separately App Sandbox-restricted CPython worker denied outside-file reads/writes, live loopback and fork; exact fixed synchronous unittest fail-to-repair and mutation refusal/cancellation/cleanup | Ordinary project runners are trusted-only; no guarantee against intentionally deceptive test logic or hard disk/memory abuse; no general Node/Swift/Rust/Java containment |
| Startup and continuity | Actual packaged synthetic loopback selection, stream, missing/empty/malformed catalog no-substitution, persisted history and reported usage; three extracted normal launches | Oldest supported macOS behavior, independent fresh install, real private tunnel and physical devices, long sleep/storage pressure |
| Usage and providers | Actual reported synthetic local/cloud token receipts, local rolling cap, known provider metadata/unknown clearly distinguished, conservative independent connection identities | Real account quota/plan entitlement, actual billing and live provider-account proof; no automatic paid fallback |
| Plugins | Typed confirmed actions and durable readback under synthetic fixtures, custom local MCP two protocol/tool/resource/prompt modes | External live credentials/permissions, product-wide generic tool or resource parity, arbitrary actions |
| Quality comparison | Actual installed OpenCode scripted local repair and denied test-write fixture passed; Chipmunk own deterministic fixture checks passed; independent benchmark scaffolding and separately graded real Apple trial | Equal-model matched independently authored tasks, measured owner preference and comparative quality; model/frontier performance cannot be inferred from tool-infrastructure tests |

The actual Apple interval benchmark's visible tests passed, but independent
edge cases failed, so it recorded zero solved tasks rather than converting
a passing infrastructure test into model-quality success. All actual
customer-account, physical-device, signing and publication decisions remain
separate. The complete current local source/test and package results are
maintained in the progress and candidate review records above.

By Wave 18, the native working-copy editor and guided test investigation
were integrated and visually qualified. The actual packaged isolated worker
also retained a Guided isolated observation separately from any ordinary
project verification. The three predeclared actual Apple on-device coding
benchmarks ran eight model requests; protected fixtures stayed exact and
infrastructure passed all three, but independent grading solved **0/3**.
A separate literal investigation produced no exact typed search suggestion
from two real requests. This makes stronger model selection and improved
explicit structured generation important next steps, not a license to infer
quality from a green infrastructure suite. See [reproducible coding repair
comparison](Coding-comparison-fixtures.md).

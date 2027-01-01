# Chipmunk native product and coding sprint

December 30, 2026, Eastern time. Owner request: a sustained development
sprint with six research and implementation tracks, coding readiness first.
The previous verified local candidate remains separate until the new changes
complete integrated qualification. The tracks below are product capability
research and concrete source implementations, not a performance comparison
against proprietary models or a claim of universal parity.

## Independent research tracks

| Track | Primary reference | Implemented workflow |
| --- | --- | --- |
| Coding | [OpenCode agents](https://opencode.ai/docs/agents/), [OpenCode snapshots](https://opencode.ai/docs/snapshots/), [Claude Code common workflows](https://code.claude.com/docs/en/common-workflows), [Codex long-horizon work](https://developers.openai.com/blog/run-long-horizon-tasks-with-codex) | Durable reviewed guided-setup recovery; richer problems/diagnostics; pinned local Git history and exact committed file comparison; bounded symbol/project search; explicit multi-round source planning and fresh handoff to guided coding. No automatic process replay or generalized shell. |
| Desktop | [ChatGPT release notes](https://help.openai.com/en/articles/6825453-chatgpt-release-notes), [ChatGPT for macOS](https://help.openai.com/en/articles/9703738-chatgpt-macos-app-release-notes), [Apple macOS design](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos/), [Apple keyboard guidelines](https://developer.apple.com/design/human-interface-guidelines/keyboards/) | Immutable chat fork and edit-as-new-branch, local private bookmarked outline, independent read-only reference windows, keyboard-first local chat switcher that preserves drafts. |
| Documents | [ChatGPT Canvas](https://openai.com/index/introducing-canvas/), [Claude Artifacts](https://support.claude.com/en/articles/17153992-what-are-artifacts-and-how-do-i-use-them), [Gemini Canvas](https://support.google.com/gemini/answer/16047321), [NotebookLM sources](https://support.google.com/gemininotebook/answer/16179559), [RFC 4180 CSV](https://www.rfc-editor.org/rfc/rfc4180.html) | Native split editor, exact selected-text model revisions, local multi-source review and citation navigation, printable PDF, project reassignment, transactional checkboxes/table grids and CSV, local tags and directional backlinks. No automatic semantic fact verification or executable preview. |
| Extensions | [MCP tool protocol](https://modelcontextprotocol.io/specification/2025-11-25/server/tools), [ChatGPT app permissions](https://help.openai.com/en/articles/20001495-managing-app-permissions-in-chatgpt), [Claude connectors](https://support.claude.com/en/articles/11176164-use-connectors-to-extend-claude-s-capabilities), [Apple EventKit authorization](https://developer.apple.com/documentation/eventkit/accessing-the-event-store) | Scoped typed local MCP profiles, metadata-only audit and conservative interrupted-call recovery, bounded manifest import/export that starts disabled, reviewed result quotation to exact original draft. Native Calendar/Reminders with explicit OS permission and bounded local query, one-shot reviewed creation only, no attendees or modifications. |
| Devices | [Apple local network privacy](https://support.apple.com/en-us/102229), [Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy), [Apple macOS design](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos/) | Exact recipient-specific live activity/approval inbox, bounded memory-only offline reading, revision-aware search, conflict-aware drafts, patch summary/exact approval validation, redacted pairing and connection diagnostics with explicit check. |
| Models | [OpenAI context/state](https://developers.openai.com/api/docs/guides/conversation-state), [Anthropic vision](https://platform.claude.com/docs/en/build-with-claude/vision), [Gemini image input](https://aistudio.google.com/docs/image-understanding), [Grok images](https://docs.grok.com/developers/model-capabilities/images/understanding), [Ollama context length](https://docs.ollama.com/context-length), [LM Studio compatible chat](https://lmstudio.ai/docs/developer/openai-compat/chat-completions) | Explicit whole-turn local context review and exact reviewed retry, optional metadata-free cloud image attachments to documented routes, one-use project-bound approval, no raw binary history, correct stream disposition and provider terminal errors. No real paid-account calls. |

## Cross-workspace coordination

- [OpenAI multi-agent guidance](https://developers.openai.com/api/docs/guides/responses-multi-agent):
  bounded independent MiniChips local-server batches with 2/3 concurrent
  requests, individual streaming/output receipt, explicit batch pause and
  final synthesis only after all required contributors complete. The server
  may queue requests; no claim of faster or better model quality.
- [ChatGPT scheduled tasks](https://help.openai.com/en/articles/10291617-scheduled-tasks-in-chatgpt)
  and [Apple notification authorization](https://developer.apple.com/documentation/UserNotifications/asking-permission-to-use-notifications):
  durable global automatic-run hold separate from per-task pauses and exact
  result navigation, generic optional notifications for new persisted automatic
  results only. No historical/manual replay.
- [Rust Cargo test](https://doc.rust-lang.org/cargo/commands/cargo-test.html),
  [pytest invocation](https://docs.pytest.org/en/stable/how-to/usage.html),
  [Microsoft VSTest](https://learn.microsoft.com/en-us/dotnet/core/tools/dotnet-test-vstest),
  [Go module behavior](https://go.dev/ref/mod): explicit approved runner
  templates with offline/no-restore dependency flags where supported, and
  truthful distinction between actual exit and executed-test evidence. The
  process still runs ordinary trusted project code with the Mac user's
  permissions; flags are not an OS network sandbox.
- Central local Activity page and optional ordered sidebar pin, exact
  destinations and local receipts, no automatic approvals or task dispatch.
  Old Artifact-version cleanup uses exact archive previews and explicit
  confirmation; pinned documents, current text, sources and last five plus
  initial version are retained.

## Acceptance gates

1. Compile Mac app and native iOS companion. Run full integrated Swift and
   web suites; independently label skipped/opt-in tests instead of counting
   them as executions.
2. Exercise real local synthetic Apple on-device workflows and an offline,
   disposable project fail/repair/pass task. Compare actual fixture results
   and verify a no-matching-test result is not a green verification.
3. Render native desktop panels in light/dark, check keyboard interactions,
   inspect representative layouts, and retain screenshots only from fixtures.
4. Verify phone simulator contract, exact approval, draft conflict, no
   replay/search/cache leakage, and named app artwork.
5. Review the hardened ad-hoc package and matching ZIP in three fresh
   temporary-library launches, checksum and build-input manifest. Preserve
   the previous candidate. No named signing credential, actual system data,
   remote account, GitHub push or publication.

Matched OpenCode/frontier-product comparisons remain a separate acceptance
experiment: identical disposable repo, same actual model and effort budget,
independent hidden tests and repeated trials, with observed latency,
interaction count, correctness and approval boundaries. The user-requested
sprint increases practical utility without implying that external model
intelligence or every historical roadmap item is complete.

## Second integration pass: usable local workflows

- Code Subagents: an explicit 2- or 3-contributor local HTTP wave, durable
  member claims and attributed partial reports. Apple on-device runs remain
  serial. Synthesis requires all required contributors to succeed; cancellation,
  restart and changed source/provider do not silently replay or continue.
- Project briefs: owner-written local context, off by default; an exact brief
  revision is separately selected in a reviewed local or cloud request. Ordinary
  sends and linked-device sends do not inherit the brief. No raw brief in receipt.
- Theme passports: bounded, data-only `.chiptheme` import and export with exact
  color/name preview and light/dark contrast checks; no executable content.
- Artifact packets: a bounded `.chippacket` collection of multiple selected
  documents; optional revisions, evidence and internal links default off. Import
  shows a manifest, validates integrity, creates new IDs transactionally and does
  not inherit access grants or trigger messaging.
- Native Agenda: reviewed selected Calendar/Reminder quotation into the exact
  original chat draft, plus a timing-only local scheduled-task handoff that stays
  unsaved/paused. No provider call, invitation or external write is implicit.
- Phone: exact completed-message text export using the system Share sheet or
  explicit clipboard action. Incomplete output, approval details and code diffs
  are excluded. Inactive export and draft-comparison sheets conceal text.
- Workspace Activity: an explicitly selected, bounded digest for copy, a local
  Artifact or a reviewed append to the original Chip draft; never auto-send.
- Model connection: explicit loopback-only catalog discovery of common local
  server ports, no credentials, redirects, inference or automatic route changes.
  Common endpoints are documented by [Ollama](https://docs.ollama.com/api/openai-models),
  [LM Studio](https://lmstudio.ai/docs/developer/openai-compat/models), and
  [oMLX](https://github.com/jundot/omlx).
- Reading controls: persisted conversation size and width, including rendered
  Markdown and math, and compact/standard/comfortable user-selected options.

This is native Mac and iPhone development, not evidence that every provider,
OS version, or external service works. The local HTTP agent overlap tests use
isolated fixtures; server hardware/model concurrency differs by deployment.

## Native interface review

The following screenshots use only disposable fixture content and are captured
from the actual native SwiftUI views rather than design mockups:

| Workflow | Preview |
| --- | --- |
| Keyboard-first chat switcher | ![Chat switcher](images/quick-chat-switch-preview.png) |
| Data-only theme preview | ![Theme preview](images/theme-passport-preview.png) |
| Selected activity digest | ![Activity snapshot](images/activity-snapshot-preview.png) |
| Local-only model catalog discovery | ![Local discovery](images/local-discovery-preview.png) |
| Explicit parallel peer review | ![Parallel review](images/parallel-review-preview.png) |
| Compact and extra-large reading | ![Compact reading](images/reading-compact-preview.png) ![Large reading](images/reading-extra-large-preview.png) |

A review also identified a genuine scheduler fairness issue: UUID sort order
randomly determined the order of tasks due at exactly the same time. Equal-time
runs now retain saved insertion order, including when a blocked route is repaired.
The regression fixture uses deliberately reversed UUID order.

| Additional native review | Preview |
| --- | --- |
| Artifact packet import | ![Packet import](images/artifact-packet-import-preview.png) |
| Artifact packet export | ![Packet export](images/artifact-packet-export-preview.png) |
| Project brief editor | ![Project brief](images/project-brief-preview.png) |

## Comparison harness

[Neutral coding comparison fixtures](Coding-comparison-fixtures.md) creates
three dependency-free Python repair tasks with identical candidate copies,
visible tests and an independent evaluator outside the candidate folders.
In a disposable validation, all faulty baseline visible suites failed and the
independent baseline scored 4/15. A reviewed manual correction of each
implementation passed the visible suites and scored 15/15; changing a visible
test invalidated its affected task (10/15 aggregate). No model or competing
product was invoked for that harness validation. This is the start of a fair,
repeatable comparison, not a competitor benchmark result.

## Integrated qualification (frozen production source)

| Test pass | Observed result |
| --- | --- |
| Mac debug, optional native interface and installed coding fixtures enabled | 635 executed and passed; 20 opt-in skipped; 655 reported, including the optional benchmark definition |
| Mac optimized, installed coding fixtures enabled | 626 executed and passed; 29 opt-in skipped; 655 reported, including the optional benchmark definition |
| Unsigned generic iPhone build | Succeeded |
| iPhone 18 Pro simulator native contract suite | 22 executed, zero failures |
| Web scaffold | Six executed, six passed |
| Signing policy and publication rollback fixtures | Four and seven groups passed respectively |

SwiftPM and Rust fixtures ran the exact selected test before and after a
reviewed source correction, and separately rejected exit-zero no-match as
proof of testing. The real .NET fixture verified compile failure and repair,
not execution of a unit test. The source timestamp bug was fixed rather than
cleaning builds to hide it. The visual fixtures exercise synthetic local data
only, including both appearances of packet import/export, project brief, theme,
quick switch, activity, scheduler, team plan and model discovery.

The local candidate is at `.build/out/v1/Chipmunk.app` with the matching
`Chipmunk-1.0.0-arm64-local.zip`. Its complete 239-input manifest, strict bundle
and ZIP checks, and three temporary-library launches passed. Observed launch
initialization was 480–536 ms on the development Mac, with 67,296–76,304 KiB
resident memory at the sampled point. These smoke measurements are not a
cross-machine or competitor benchmark. The previous candidate is retained;
local ad-hoc signing is not a notarized customer release.

Final optimized live workflows also passed Apple on-device chat, personal Chip,
MiniChips, code review, scheduled task, memo/sources/versions and restored
workspace; actual two-file model Python repair passed its two real tests on
the first proposal. Live independent Code Subagents and MiniChips synthesis,
synthetic loopback MCP one-shot tool access, and offline Gradle/JUnit reviewed
repair passed. The local code reviewer found the actual empty-array defect but
invented a test path, evidence that model text still needs human verification.
A harder interval repair with the actual Apple route was not solved in the
first bounded trial: three proposals were declined by the test's conservative
review gate, visible tests remained failing and independent checks scored 0/5.
The unbounded trial was stopped after about three minutes; the new benchmark
uses structured 30-second cancellation and an 8 KiB per-proposal output cap.

A second bounded diagnostic trial completed in 11.7 seconds. All three
proposals remained rejected (unapproved set/any/keyword syntax); reviewing the
actual synthetic text also found incorrect duplicate handling, failure to
discard zero-length intervals, and a proposal that rejected empty input.
No rejected code ran. This separates review-gate restrictions from concrete
algorithm mistakes and is evidence against claiming broad model coding parity.

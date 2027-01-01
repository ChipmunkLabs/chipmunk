# Mac roadmap review

The local Mac release candidate at build 100 qualifies a specific set of
workflows, not universal compatibility or public-distribution readiness. This table distinguishes code and repeatable local checks from
release decisions that still need a person, another device or a third party.
The current work adds a second Apple client without changing the portable
core decision. The separate Node prototype remains supported by its tests.

| Track | Implemented locally | Remaining qualification |
| --- | --- | --- |
| Desktop and storage | Packaged SwiftUI/AppKit window, projects, persistent regular and Chip/MiniChip histories, drafts, recovery, editable artifacts, backup, safe storage preview and reviewed file tools | Upgrade, rollback, low-disk and uninstall rehearsal on the oldest target. Exercise VoiceOver, IME, contrast and multiple displays with an owner. |
| Local models | Shared bounded OpenAI-compatible catalog parser, exact model choice and keyless Apple on-device route. Real Qwen3.5 4B via oMLX and native Apple synthetic prompts passed historically. Apple context counted exactly where available. | Hardware/OS availability varies; model quality and additional runtimes depend on independent matched tests. Missing selection never silently falls back. |
| Plugins and Code Review | Seven service adapters, scoped read grants, typed one-shot writes for GitHub, Gmail, Slack, Linear and Sentry, exact preflight/readback journals, inert custom local MCP tools/resources/prompts and a disposable starter. Native agenda has explicitly approved local create workflows. | Use authorized accounts and OS permission to qualify real mutations and revocation; fixtures do not establish provider eligibility. No arbitrary tool loop, bulk send or hidden grant. |
| Providers | Local-only projects, exact per-turn previews for optional OpenAI/Claude/Gemini/Grok APIs, conservative model capabilities and local recorded usage; no automatic paid fallback. | Real API billing/revocation needs owner-approved accounts; plan availability is not assumed. Provider-reported limits are separate from Chipmunk’s optional rolling cap. |
| Coding | Scoped source navigation and exact proposals; durable edit/reverse journals, named runner receipts, guided fail→review→repair→verify, Code Subagents and a separately signed optional CPython worker for exact reviewed tests. Actual packaged file/network restriction and fail→pass verified. | Ordinary toolchains are trusted-only; external toolchains and dependency setups vary. No generalized hostile-code isolation or competitive parity claim. |
| Scheduled work and MiniChips | One Mac owns execution, guided schedule creation, missed-run recovery, saved results, project and artifact change checks, persisted room history/drafts and bounded handoffs | Check long sleep and repeated daily use on intended hardware. No claim of always-on service while the app is quit. |
| Companion | In-app scratch editor with typed requests and opt-in speech, selection verification, reviewed changes and undo | Physical microphone, permission denial and interruption tests remain. Control is limited to Chipmunk. |
| Desktop pet | Opt-in pixel/plush/custom Desktop Chip, quiet mode, activity routing, menu bar and placement; local repeated open/close and focus checks. | Owner experience and idle energy measurements on target machines. |
| Remote client | Single-item grants plus whole-workspace Mac/iPhone client, scoped catalog, typed mutations, confirmed edit previews and durable receipts tested over loopback. iPhone simulator and unsigned build verified. | Test two physical devices over a private tunnel, sleep, network changes and recovery. |
| Release | [Build guide](Mac-release.md), local signature check, private ZIP and isolated launches | Final dependencies and privacy review, product clearance, distribution signing, notarization, clean-device install, owner approval. |

Use [the progress record](../V1_PROGRESS.md) for actual runs. The separate
[one-item link guide](Mac-Link.md) applies to a smaller permission grant.
A local validation pass does not authorize a public rollout.

For coding-first task readiness, see [real-task coding guide](Coding-real-task-guide.md) and the [delivery audit](ROADMAP-delivery-audit.md). Local fixture and live on-device results do not establish commercial parity, protection from arbitrary untrusted repositories or qualified distribution. The isolated Python worker is a narrower verified facility; ordinary checks remain trusted-only.

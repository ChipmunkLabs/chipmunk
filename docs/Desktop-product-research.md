# Native desktop productivity and distribution review

December 30, 2026. Six independent implementation workstreams reviewed
primary product/platform documentation and the existing Chipmunk checkout.
These are capability comparisons, not matched performance benchmarks.
The selected workflows are designed around a local-first workspace and
explicit approvals; this is not a claim of frontier-model quality or
universal product superiority.

| Workstream | Reference behavior | Chipmunk implementation |
| --- | --- | --- |
| Native chat navigation | [Apple keyboard guidelines](https://developer.apple.com/design/human-interface-guidelines/keyboards/), [ChatGPT macOS release notes](https://help.openai.com/en/articles/9703738-chatgpt-macos-app-release-notes) | Command-F conversation find with Command-G/Shift-Command-G, one literal excerpt per matching message, stale-result rejection, no inference. Option-Command-F remains workspace search. |
| Repeatable work | [ChatGPT Projects](https://help.openai.com/en/articles/10169521-projects-in-chatgpt), [Claude Skills](https://support.claude.com/en/articles/12512176-what-are-skills), [Gemini reusable instructions](https://support.google.com/gemini/answer/18560919) | Local Saved prompts in Chat and MiniChips, bounded fill-in fields, preview, append to editable draft, no executable skills or hidden context. Backup includes recipes; paired devices do not receive the raw collection. |
| Coding evidence | [OpenCode snapshots](https://opencode.ai/docs/snapshots/), [Claude Code checkpointing](https://code.claude.com/docs/en/checkpointing), [Codex long-horizon tasks](https://developers.openai.com/blog/run-long-horizon-tasks-with-codex) | Explicit evidence artifact from a guided coding workflow, recording baseline/repair rounds, observed selected-file changes and named check receipts. Raw output off by default; not source rollback or automatic restart. |
| Desktop utility | [Apple menu bar](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar), [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra), [macOS design](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) | Redacted live menu-bar Activity panel with pending review priority, errors, running work and stale-safe owning-page navigation. Does not approve or execute a task, and works when Desktop Chip is hidden. |
| Model setup | [Apple Foundation Models](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel), [Ollama API](https://docs.ollama.com/api/openai-models), [LM Studio compatibility](https://lmstudio.ai/docs/developer/openai-compat/models) | On-device/local model diagnostics, explicit catalog recheck, actionable failure classifications and manually copied redacted report. Catalog availability is not generation verification. |
| Signing and customer review | [Apple distribution](https://developer.apple.com/macos/distribution/), [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), [GitHub Apple certificate setup](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) | Local vs customer archive separation, exact approved Developer ID name/team, verified Apple-issued signer, protected manual review workflow and independent notarization/Gatekeeper verification. No real credentials or public release. |

The additional owner-facing manual updater is built against
[GitHub's releases API](https://docs.github.com/en/rest/releases/releases):
stable version comparison from a fixed official repository, only on a
reader's click, no cookies/credentials/redirects, no binary downloads or
installation, and a fixed browser link to review releases. No live release
probe was performed in development.

## Preview

All examples below use synthetic local fixtures.

<p align="center">
  <img src="images/saved-prompts-preview.png" width="600" alt="Saved prompts library showing fill-in variable and editable draft insertion" />
  <br />
  <img src="images/model-diagnostics-preview.png" width="390" alt="Local catalog diagnostic report with redacted copy action" />
  <img src="images/software-updates-preview.png" width="390" alt="Manual public GitHub release update checker in Help settings" />
</p>

## Remaining qualification

Real Developer ID and notarization, fresh non-developer Mac install/upgrade,
supported macOS versions, physical iPhone pairing, live provider credentials
and real comparable tasks with the same model still require owner-authorized
qualification. The prepared GitHub workflow is for a private protected
review artifact, not automatic publication. See [release signing](Release-signing.md)
and the [roadmap delivery audit](ROADMAP-delivery-audit.md). No claim is made
that a model picker, prompt template, version check or signed binary alone
meets the full product quality bar.

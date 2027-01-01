# Release-readiness checklist

This is a practical go/no-go checklist for Chipmunk's first customer build.
The observed local candidate is **not a public or customer release**. A passing
build, local inference test, or attractive screenshot cannot establish account
eligibility, physical-device compatibility, notarization, or product support.

## Installation and packaging

The existing local review candidate under `.build/out/v1` was previously
reported to pass archive checksum, hardened ad-hoc signature, bundled
resources, and isolated temporary-library launches. It is Apple silicon only.
That evidence applies to the recorded candidate and its input manifest, not
unbuilt changes made afterward. Rebuild and reverify the selected final source
revision before handing the bundle to anyone.

A concrete packaging defect was fixed in this pass: the app, ZIP, and checksum
could previously be replaced separately. A failure between replacements could
mismatch files or lose the prior app. Publication now stages and verifies the
new bundle before changing output, locks the output directory, retains the
whole previous set, and rolls back failed moves or final verification. The
seven synthetic filesystem regressions cover successful commit, failed final
verification, interrupted new-app movement, failed initial install, lock
contention, missing staged artifacts, and refusal to overwrite an unexpected
destination during rollback:

```bash
bash Tools/test-package-publish.sh
```

These regressions do not compile, sign, submit, launch, or modify the actual
release candidate. The packaged app is still built and checked separately:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
```

Both the extracted and published app are checked for strict signature,
required resources and matching recursive bundle contents. An authorized
Developer ID release uses a separate version/build directory under
`.build/out/distribution/`; its final, post-staple ZIP and checksum join the
app in the same rollback-protected transaction. The extracted and published
distribution apps must pass stapler and Gatekeeper verification before commit.
No signing/notarization account or actual distribution release was exercised
in these shell-only changes; that remains an explicit release gate.

If a crash or a filesystem problem prevents rollback, the publication lock
and staging directory are deliberately retained. See `.publish-lock/stage`
inside the relevant output directory to locate the staged files. The
`.previous-package` directory inside that staging directory may contain the
only intact copies of the prior artifacts. Stop other packaging processes;
inspect the old/new bundle, ZIP and checksum as a set, preserve copies and
recover a coherent set before removing the lock. Never delete the lock or
staging directory merely to silence the failure. `verify-candidate.sh` refuses
verification during an active or interrupted publication.

## Remaining release gates

| Gate | Evidence available | What must happen before customer distribution |
| --- | --- | --- |
| Repeatable macOS package | Local arm64 ad-hoc candidate and package verification. | Rebuild from a reviewed source revision, verify the matching build-input manifest, check the new ZIP checksum/signature/resources, and rehearse deployment on a clean account. |
| Developer ID distribution | A separate final post-staple archive/checksum workflow exists; no distribution signing or Apple submission was performed in this audit. | Owner-authorized signing with the intended identity, notarization, stapled-ticket verification, Gatekeeper check on a clean target, and a versioned distributable archive. |
| Supported systems | Deployment target macOS 13; current-code tests on one supported Apple silicon Mac. | Exercise oldest claimed OS, a current clean Mac, and unsupported-model paths; either explicitly limit release claims to tested hardware or qualify additional targets. |
| Model providers | Local mock suites and actual Apple on-device samples; one earlier Qwen/oMLX rehearsal. | Qualify other advertised runtimes and actual account-backed cloud inference, error/retry and billing with authorized test credentials. Don't infer hosted plan access or quota. |
| External actions | Typed GitHub, Gmail, Slack, Linear, and Sentry paths have injected transport and authorization tests. | Rehearse scope, target and receipt behavior with intentionally non-production accounts before advertising support for live writes. Do not ship a claim that all account setups are compatible. |
| iPhone companion | Simulator tests and unsigned generic iOS build. | Physical-device install, pairing over the owner's private network, reconnect/sleep/revocation rehearsal, distribution signing and applicable store submission requirements. |
| Data recovery | Backup/restore, damaged-record and lease checks have local fixture coverage. | Manual install/update/rollback/uninstall and interrupted/low-storage trials using isolated sample libraries on release-target systems. |
| Accessibility & resources | Native keyboard controls, light/dark and narrow/wide synthetic UI renders, finite local limits. | Manual VoiceOver, full keyboard workflow, input methods, denied permission paths, multiple displays, battery/idle-energy and extended workload checks. |
| Product readiness | MIT project license and bundled notices in local package; guides describe local data, external routes, and review boundaries. | Verify third-party assets/licenses and branding, provider/API terms for the actual commercial use, privacy/data-handling disclosures, support and update policy, pricing/license decision, and explicit owner approval. |

GitHub CLI reads and reviewed writes bind the explicitly selected login and
stable numeric user ID to one non-refreshing credential. The same bearer
verifies actor, performs the fixed request and checks its readback; the
credential is not persisted or shown, and an independent active CLI switch
cannot replace the authorized actor. Synthetic account-switch, deadline and
wrong-actor fixtures passed. Live provider-account qualification remains
separate. Current slug-based GitHub write routes still require conservative
receipt verification; external target rename/replacement or audience
changes during a request are not a provider transaction lock.

The initial beta target is an owner-operated, trusted-project local Mac
evaluation on the qualified Apple silicon hardware: local chat and
organization, supported Apple/oMLX inference, reviewed coding and MiniChips
reports, and desktop controls. Unqualified account writes and physical
iPhone pairing are separate experiments. Test at least five independent
repo tasks with unchanged tests and five three-turn MiniChips briefs;
record correctness, evidence, human interactions, time, costs, recovery
and model/route. Do not advertise equivalence to or superiority over
OpenCode or Grokbot from synthetic fixtures or a single live-model run.
The edit journal supports exact-version recovery, not a full guided-job
restart. Structured MiniChips retry requires original unfinished profiles
and models; ordinary sequential handoff may combine original completed turns
with current profiles/models. The new bounded serial Code Subagents review
(approved snapshots, 2–6 roles, optional synthesis and report artifact; no
autonomous tools or writes) requires final combined-candidate qualification.

Custom local plugin manager: the user adds an HTTP numeric loopback MCP
endpoint with explicit port (localhost becomes 127.0.0.1), manually discovers
up to five pages (100 tools and 512 KiB total descriptors), inspects the full
advertised descriptor, and approves canonical typed or raw JSON arguments
for exactly one call. Typed forms support a bounded JSON Schema subset;
advanced constraints are validated by the server. Named profiles bind the
server, tool and full descriptor digest to workspace or the specific project;
saved profiles contain optional non-secret arguments but never permissions.
Restored profiles start disabled. Project calls require explicitly enabled,
matching session profiles, and are blocked in invalid/local-only projects.
Every call additionally requires fresh human approval. A new session rechecks
the selected schema and current scope before dispatch; stale/revoked profiles
fail closed. A local server can still change behavior without changing the
descriptor or be replaced by another process on the same port.

The data-only `.chipplugin` manifest workflow supports explicit export and
one-shot reviewed import under a user-selected current scope. Strict JSON
key allowlists, a 64 KiB/24-template bound, regular-file/no-symlink reads,
canonical preview, unique new definition IDs, duplicate-name rejection and
exact fingerprint binding ensure installation carries no credentials,
arguments, scope IDs, audit data, executable instructions, discovery or
permission. Import does not contact the endpoint or enable profiles; actual
discovery and matching session enablement remain separate. Cached discovery
may be forgotten and all scope permissions revoked explicitly. Chipmunk's
format is not the public MCP Registry server.json or a runnable extension
bundle. See [MCP Registry metadata](https://github.com/modelcontextprotocol/registry/blob/main/docs/reference/server-json/generic-server-json.md),
[ChatGPT plugin installation](https://help.openai.com/en/articles/20001256-plugins-in-chatgpt)
and [Claude desktop extension installation](https://support.claude.com/en/articles/10949351-getting-started-with-local-mcp-servers-on-claude-desktop).

A local metadata-only journal records approved, dispatching and terminal
states before dispatch. It retains at most 200 receipts with tool name,
opaque IDs, descriptor fingerprint, time and outcome (no endpoints,
arguments, result bodies or credentials); crash recovery distinguishes
not-dispatched from uncertain effects and never resubmits. Audit write
failures block new calls, and reset removes local definitions/templates and
receipts. A bounded cancellation notification targets the exact active
request without claiming reversal. JSON and finite SSE streamable HTTP are
supported; legacy SSE, stdio/subprocess, credentials and remote URLs are not.
Successful regular-chat responses can optionally supply explicitly selected
text blocks (16 KiB total) through a separate exact draft-insertion review.
The original chat, scope, active profile, discovery, successful receipt and
unchanged draft must match; the one-time append quotes every line as untrusted
data and never sends a message, invokes a model or resolves external resources.
No-origin/MiniChips responses remain manual. Draft review is memory-only,
separate from audit metadata.

The original release qualification exercised a disposable local fixture;
the extended profiles/typed schema/journal/pagination behavior requires
combined fixture and UI qualification before any stronger product claim.

Research sources: [MCP tools](https://modelcontextprotocol.io/specification/2025-11-25/server/tools),
[MCP transports](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports),
[MCP cancellation](https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/cancellation),
[ChatGPT app permissions](https://help.openai.com/en/articles/20001495-managing-app-permissions-in-chatgpt)
and [Claude connectors](https://support.claude.com/en/articles/11176164-use-connectors-to-extend-claude-s-capabilities).
The implementation deliberately does not claim hosted OAuth connectors,
interactive remote MCP apps, unrestricted write access or competitor parity.


Native macOS EventKit Calendar and Reminders is a separate on-device adapter
with lazy store creation, explicit per-entity OS authorization, modern and
macOS 13 fallback usage descriptions, exact selected destination and bounded
query (31 days, 100 displayed summaries), and one reviewed create-only
commit. It never creates attendees, sends invitations, changes or deletes
existing objects, sends model context, persists account data or automatically
retries an uncertain save. Calendar accounts may synchronize separately;
local-only/invalid projects deny the integration. Selected native agenda
titles and displayed times can enter only the original regular chat draft
after exact query, range, destination, scope, origin and original-draft
review; no source IDs/account names, auto-send or provider transition occurs.
Cloud still requires its normal separate exact approval, and stale prior
cloud previews are rejected. An explicit one-item future timing handoff
can open a new unsaved, once, paused local ScheduleEditor draft, with no
source IDs, access, persistence or automatic execution. Timing-only is the
default; quoted title/time inclusion is a separate opt-in. The existing
scheduler's review applies to any later save or enablement. Mock backend
tests exercise denial, selection, dates, cancellation and ambiguous save
outcomes plus draft/timing handoff and synthetic cloud review; real
EventKit permission, sync and creation are not qualified here. Apple documents
that reading EventKit data requires full authorization, not a read-only
grant: [accessing the event store](https://developer.apple.com/documentation/eventkit/accessing-the-event-store),
[Calendar usage description](https://developer.apple.com/documentation/bundleresources/information-property-list/nscalendarsfullaccessusagedescription)
and [Reminders usage description](https://developer.apple.com/documentation/bundleresources/information-property-list/nsremindersfullaccessusagedescription).

Additional optional cloud routes: Gemini Developer API uses Google’s native
v1beta text SSE and filtered model catalog, including bounded pagination;
Grok uses the current xAI/Grok language model catalog and stateless
Responses API with storage disabled. API credentials are explicitly supplied
by the user, held in memory by default, and never included in a request URL
or usage ledger. Optionally remember a successfully verified key in the
macOS device-only, nonsynchronizing Keychain. Launch reads only opaque
references; reconnect is explicit. Forget removes the local key and connection,
not the provider's remote key. Full reset removes saved keys, retaining any
failed deletion reference for retry. Each text request needs existing exact-content approval and respects
local-only project policy. No automatic tool use, fallback, provider plan
eligibility, external data retention guarantee, or account quota is inferred.
Grok's output token cap limits visible output, not reasoning costs. Gemini
reports candidate and thought tokens separately; known output totals combine
them when reported. Compatible text capabilities and actual billing remain
account-dependent. Catalog and streaming behavior are covered by synthetic
fixtures; perform separate opt-in live account qualification before claiming
commercial reliability. API references:
[Google models](https://aistudio.google.com/api-reference/models),
[Google generation](https://aistudio.google.com/api-reference/generate-content),
[Grok language models](https://docs.grok.com/developers/rest-api-reference/inference/models),
and [Grok Responses](https://docs.grok.com/developers/rest-api-reference/inference/responses).

The product can be used as a trusted-project local beta within its tested
scope. A limited opt-in private evaluation is a separate product decision,
not proof of public-release readiness. See [Mac installation and recovery](Mac-release.md),
[User guide](User-guide.md) and [Roadmap delivery audit](ROADMAP-delivery-audit.md)
for the detailed workflows and limitations.

Developer attribution is displayed as Donghui Kim. The local candidate is
ad-hoc signed; this is not a certificate-backed developer identity. A separate
self-signed certificate would only serve controlled local testing and cannot
replace an Apple Developer ID and notarization for customer distribution.
No existing rejected signing identity, keychain trust setting or notary
profile was used or changed in this pass.

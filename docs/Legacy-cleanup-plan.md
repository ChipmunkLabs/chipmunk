# Legacy Cleanup Plan

**Issue**: [#31 — Maintenance: retire or archive legacy Node/web scaffold and unused files](https://github.com/ChipmunkLabs/chipmunk/issues/31)
**Audited against**: `origin/main` commit `e6115ff` (merge of PR #38, 2027-01-01)
**Status**: audit only — no source file was deleted, moved, or changed.

An earlier draft of this plan exists outside the repository, based on
`2ef7852`. It is treated here as an unverified draft; every claim below
was re-checked against `e6115ff`.

---

## Corrections to the earlier draft

The draft was mostly right about the scaffold itself but wrong on
several inventory facts:

1. **`data/sessions/*.json` is not tracked.** `.gitignore` ignores `/data/`;
   session files are local runtime artifacts, not repository content.
2. **`ROADMAP.md`, `PROGRESS.md`, `AGENTS.md`, `CLAUDE.md` are not
   tracked.** They are ignored, owner-local files. The repository tracks
   no roadmap or progress file other than `V1_PROGRESS.md`.
3. **`docs/design-system-*` files no longer exist**, and no `*.sh`
   removal candidates remain: every script under `Tools/` is an active
   build, signing, or qualification script.
4. **`tests/` is mixed.** Only `tests/ollama.test.js` is legacy; the
   Swift suites `tests/ChipmunkCoreTests/` and `tests/ChipmunkAppTests/`
   are current and are the primary test targets in `Package.swift`.
5. **`npm test` is still part of the documented qualification.**
   `docs/Mac-release.md` ("Repeatable checks") lists it alongside the
   Swift test commands; the draft treated it as optional.
6. **The draft's phase-4 command `git clean -fd public src tests` was
   wrong** for any real cleanup: tracked files need `git rm` or `git mv`,
   and `git clean` only removes untracked artifacts.

---

## Inventory: tracked legacy components

The Node/web prototype dates from commit `c35c9fb` ("Add Stage-0 local
host and chat UI scaffold") and totals **8 tracked files, 1,082 lines**.

| File | Lines | Purpose | Referenced by | Classification |
|------|-------|---------|---------------|----------------|
| `package.json` | 14 | Manifest; `npm start` → `node src/host.js`, `npm test` → `node --test tests/`; zero dependencies; `engines.node >= 20` | `docs/Mac-release.md`, `CONTRIBUTING*.md`, `docs/User-guide.md` | **Retain** |
| `src/host.js` | 276 | Loopback HTTP host, REST routes, SSE streaming | `package.json` start script; doc mentions | **Retain** |
| `src/ollama.js` | 107 | Ollama client and stream parser | `src/host.js`, `tests/ollama.test.js` | **Retain** |
| `src/store.js` | 130 | JSON session persistence, message state model | `src/host.js`; cited as the design source in Swift comments (`Sources/ChipmunkCore/Models.swift:3`, `Sources/ChipmunkCore/SessionStore.swift:140`) | **Retain** |
| `public/index.html` | 47 | Prototype single-page UI | served by `src/host.js` | **Retain** |
| `public/app.js` | 275 | Prototype client UI, SSE parsing | served by `src/host.js` | **Retain** |
| `public/style.css` | 142 | Prototype styles | `public/index.html` | **Retain** |
| `tests/ollama.test.js` | 91 | Node test runner suite for `src/ollama.js` (6 tests) | `npm test`; listed in `docs/Mac-release.md` checks | **Retain** |

**No removal candidate is proven yet.** The issue's own acceptance
criteria require that the working original scaffold not be deleted until
its replacement and archival plan are explicitly reviewed. This audit
therefore **recommends archiving** the prototype into a documented
legacy location, implemented in a separate PR (see the staged plan
below); retain-in-place remains the fallback if review rejects the move.

### Inventory: current components (not legacy)

| Component | Evidence it is current |
|-----------|------------------------|
| `Package.swift`, `Package.resolved` | SwiftPM manifest for `ChipmunkCore` / `ChipmunkApp`; no legacy paths bundled. |
| `Sources/` (434 tracked Swift files) | The native macOS app; references to the prototype are comments only (see below). |
| `tests/ChipmunkCoreTests/`, `tests/ChipmunkAppTests/` | SwiftPM test targets with explicit `path:` entries. |
| `Phone/` | iPhone companion Xcode project with its own tests. |
| `Tools/` (36 tracked files) | Active build/signing/qualification scripts (`make-app.sh`, `qualify-local.sh`, `verify-candidate.sh`, `package-publish.sh`, isolated-runner sources, fixture generators). **None references `src/`, `public/`, `npm`, or the legacy tests.** |
| Fixtures | `Tools/coding-comparison-fixtures.py`, `Tools/custom-mcp-fixture.py`, `Tools/opencode-local-fixture.py`, `tests/ChipmunkAppTests/WorkspaceModelFixture.swift`, `Phone/Tests/` fixture tests — all current, none tied to the prototype. |
| `V1_PROGRESS.md` | Tracked and linked from `README.md`, `docs/ROADMAP-delivery-audit.md`, `docs/Mac-roadmap-status.md`, and i18n READMEs; it is the verification record, not legacy. |
| `docs/` guides and `docs/images/` | Current product guides; `docs/User-guide.md` carries the "Original Node/web prototype" section that `README.md` links to. |
| `README*.md`, `CONTRIBUTING*.md` (3 languages each), `docs/i18n/` (14 languages) | Current documentation; 14 i18n files mirror the `npm start` / prototype mentions and would need coordinated updates if the scaffold moves. |
| `.github/ISSUE_TEMPLATE/bug_report.md`, `.vscode/launch.json` | Current; launch.json configures Swift launch configs only. |
| `LICENSE` | MIT license. |

### Ignored generated artifacts (untracked — not archive/remove candidates)

`.gitignore` keeps these out of the repository; cleanup never touches
them: `/data/` (prototype session files), `/node_modules/`, `.build/`,
`.swiftpm/`, `DerivedData/`, `/AGENT*.md`, `/AGENTS.md`, `/CLAUDE*.md`,
`/ROADMAP.md`, `/PROGRESS.md`, `/.claude/` and other local settings,
credentials/secrets patterns, `*.sqlite*`, model weights, and logs.
The draft's "Archive" table listed some of these as repository files;
they are not.

---

## Reference trace (verified at `e6115ff`)

- **Swift targets**: no code imports, resources, or runtime reads from
  `src/` or `public/`. The only references are design-provenance
  comments: `Models.swift:3` and `SessionStore.swift:140` ("Mirrors the
  Stage-0 prototype's session shape (src/store.js)"),
  `SessionStore.swift:1452`, `ChatViewModel.swift:43`. `Package.swift`
  bundles none of the legacy files.
- **Qualification scripts**: zero matches for `npm`, `node`, `src/`, or
  `public/` across `Tools/*.sh` and `Tools/*.py`. The legacy tests run
  only through `npm test`, documented in `docs/Mac-release.md`.
- **Packaging**: `make-app.sh` and `package-publish.sh` package the
  Swift app; the prototype is excluded.
- **Tests**: `npm test` passes locally — 6/6 tests green on Node
  v26.15.1 (verified during this audit).
- **README and docs**: `README.md` ("Project status") says the
  prototype is preserved and links to
  `docs/User-guide.md#original-nodeweb-prototype`; `CONTRIBUTING.md`
  (and its ko / zh-CN translations) describe `src/`, `public/`, and
  `tests/*.test.js` as "preserved deliberately … do not delete or
  replace them without discussing the plan."

---

## Session storage path and ignore-rule migration risks

The prototype resolves its data directory from its own source tree, not
the working directory: `src/store.js:18` computes
`DATA_DIR = path.join(__dirname, '..', 'data', 'sessions')`, and
`src/host.js:30` anchors `public/` the same way. Moving the scaffold to
a legacy directory therefore moves the effective store with it, while
`.gitignore` anchors the store rule to the repository root (`/data/`).
Consequences for an archive move:

- **Existing local data is preserved, not moved.** The root `data/`
  directory (ignored, untracked) stays where it is. The archived
  prototype would otherwise start against a new, empty nested store;
  the archive PR must decide explicitly whether to copy the session
  files or leave the old store untouched — and must not delete it.
- **Ignore rules need updating.** `/data/` no longer matches a nested
  store location, so the archive PR must add the nested path (or
  de-anchor the rule) to keep archived runtime data untracked. The
  `/node_modules/` rule is root-anchored as well (and listed twice in
  `.gitignore`).
- **Tracked static assets move safely.** `public/` is tracked and
  resolved relative to `src/`, so moving `src/` and `public/` together
  keeps the prototype runnable in place; only the untracked data
  directory detaches.

---

## Staged migration and rollback plan

**Phase 0 — this audit.** No changes. Classification above is the
decision input for review.

**Phase 1 — recommendation: archive the prototype.** Move the 8
scaffold files to a documented legacy location (e.g. `Legacy/prototype/`),
note the move in `CONTRIBUTING.md` and `docs/User-guide.md`, and
implement it **in a separate PR** so this audit stays reviewable on its
own. The move must carry the migration risks above: preserve the root
`data/` directory untouched, update the `.gitignore` data rule for the
nested store, and fix the `package.json` script paths. Coordinated doc
edits cover the three `CONTRIBUTING*.md` files, `docs/Mac-release.md`,
`docs/User-guide.md`, `README.md`'s anchor link, and the 14 i18n files
that mirror them — a real migration, not a rename. Retain-in-place
remains the fallback if review rejects the move.

**Phase 2 — execute and verify.** On the archive branch: move the
files, update the reference points, then run the gate below. A single
revertable commit keeps rollback trivial: `git revert` restores the
prior layout with no data loss, since history already preserves the
prototype and the root `data/` directory is never touched.

**Phase 3 — eventual removal.** Only after review, and only alongside
the Swift replacement being declared complete: `git rm` the archived
scaffold, drop `npm test` from `docs/Mac-release.md`, and prune the doc
sections. A tag (for example at the pre-removal commit) preserves the
history alongside the existing `v1.0.0` tag.

### Tests required before any archive or removal

1. `bash Tools/qualify-local.sh` — the verification baseline:
   reproducible Mac qualification without live inference, provider
   credentials, or physical devices. Note it does **not** run the
   legacy JS suite, so it must be paired with:
2. `npm test` — the legacy suite itself (currently 6/6 passing).
3. `Tools/verify-candidate.sh` — packaging still works with the moved
   or removed files.
4. README/user-guide link check — the `#original-nodeweb-prototype`
   anchor and CONTRIBUTING paths must not break.

---

## Verification run during this audit (at `e6115ff`)

- `bash Tools/qualify-local.sh` (the designated baseline) — exit 0;
  1,458 tests across its four qualification runs (182 + 1,219 + 6 + 51),
  all passing, no failures. The serial baseline also showed no
  `ChatViewModelOrchestrationTests` timeouts.
- `npm test` — 6/6 passing (Node v26.15.1).
- `swift test --skip ZZDesignCompareTests` — 1,276 tests in 322 suites;
  an earlier parallel run showed timing timeouts confined to
  `ChatViewModelOrchestrationTests` (28 issues, then 25 on an immediate
  re-run), so they are pre-existing flakiness at `e6115ff` rather than
  regressions: this branch changes only this markdown file.
  No legacy-scaffold test failed.

---

## Conclusion

The legacy scaffold is small (8 files, ~1,082 lines), dependency-free,
unreferenced by any Swift code or Tools script, and still green. Every
tracked component is classified **retain**; no file is a proven removal
candidate today. This audit **recommends archiving the prototype into a
documented legacy location in a separate PR** (Phase 1), carrying the
session-storage and ignore-rule risks documented above, preserving the
existing local `data/` directory, using `bash Tools/qualify-local.sh`
as the verification baseline, and rolling back with a single revert.
Retain-in-place remains the fallback if review rejects the move.
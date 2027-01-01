# Chipmunk documentation translations

The English [README](../../README.md) and [contributing guide](../../CONTRIBUTING.md)
are the canonical source for all Chipmunk documentation. Every translated page keeps
a language selector at the top, links back to English, and links to its own
contributing guide.

All translations in this directory were made from English source commit
[`5d27b54`](https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54) (2027-01-01).
When a translation and the English text disagree, the English text wins.

## Language index

| Language | Locale | README | Contributing | Review status |
| --- | --- | --- | --- | --- |
| English (canonical) | `en` | [README.md](../../README.md) | [CONTRIBUTING.md](../../CONTRIBUTING.md) | Source |
| Korean | `ko` | [README.ko.md](../../README.ko.md) | [CONTRIBUTING.ko.md](../../CONTRIBUTING.ko.md) | Existing translation, synced to `5d27b54`; contributing guide added |
| Simplified Chinese | `zh-CN` | [README.zh-CN.md](../../README.zh-CN.md) | [CONTRIBUTING.zh-CN.md](../../CONTRIBUTING.zh-CN.md) | Existing translation, synced to `5d27b54`; contributing guide added |
| Traditional Chinese | `zh-TW` | [README](zh-TW/README.md) | [CONTRIBUTING](zh-TW/CONTRIBUTING.md) | Awaiting native-speaker review |
| Spanish | `es` | [README](es/README.md) | [CONTRIBUTING](es/CONTRIBUTING.md) | Awaiting native-speaker review |
| French | `fr` | [README](fr/README.md) | [CONTRIBUTING](fr/CONTRIBUTING.md) | Awaiting native-speaker review |
| German | `de` | [README](de/README.md) | [CONTRIBUTING](de/CONTRIBUTING.md) | Awaiting native-speaker review |
| Hindi | `hi` | [README](hi/README.md) | [CONTRIBUTING](hi/CONTRIBUTING.md) | Awaiting native-speaker review |
| Arabic (Modern Standard) | `ar` | [README](ar/README.md) | [CONTRIBUTING](ar/CONTRIBUTING.md) | Awaiting native-speaker review; RTL |
| Bengali | `bn` | [README](bn/README.md) | [CONTRIBUTING](bn/CONTRIBUTING.md) | Awaiting native-speaker review |
| Brazilian Portuguese | `pt-BR` | [README](pt-BR/README.md) | [CONTRIBUTING](pt-BR/CONTRIBUTING.md) | Awaiting native-speaker review |
| Indonesian | `id` | [README](id/README.md) | [CONTRIBUTING](id/CONTRIBUTING.md) | Awaiting native-speaker review |
| Urdu | `ur` | [README](ur/README.md) | [CONTRIBUTING](ur/CONTRIBUTING.md) | Awaiting native-speaker review; RTL |
| Russian | `ru` | [README](ru/README.md) | [CONTRIBUTING](ru/CONTRIBUTING.md) | Awaiting native-speaker review |
| Japanese | `ja` | [README](ja/README.md) | [CONTRIBUTING](ja/CONTRIBUTING.md) | Awaiting native-speaker review |
| Nigerian Pidgin | `pcm` | [README](pcm/README.md) | [CONTRIBUTING](pcm/CONTRIBUTING.md) | **Priority native-speaker review**; no standard written form |
| Egyptian Arabic | `ar-EG` | [README](ar-EG/README.md) | [CONTRIBUTING](ar-EG/CONTRIBUTING.md) | **Priority native-speaker review**; colloquial register |

The new translations were checked against the English canonical for structure
(headings, tables, code blocks, images, links, version numbers) and meaning, but
no native-speaker review has happened yet. Nigerian Pidgin and Egyptian Arabic
are marked as priority reviews: both are living spoken varieties without a
settled written convention, so a native maintainer's judgment matters most there.

## File layout

- Root translations that predate this index keep their existing URLs:
  `README.ko.md`, `README.zh-CN.md`, `CONTRIBUTING.ko.md`, `CONTRIBUTING.zh-CN.md`.
- Every other locale lives in `docs/i18n/<locale>/README.md` and
  `docs/i18n/<locale>/CONTRIBUTING.md`.
- Links inside nested pages are recalculated relative to `docs/i18n/<locale>/`
  (repository-root paths gain a `../../../` prefix), so they resolve correctly
  on GitHub.

## Syncing and reviewing translations

English is canonical. When the English README or contributing guide changes:

1. Update the English documents first and let that change land on `main`.
2. For each locale, diff the English change against the translated page and
   update every affected section. Keep heading order and levels, code blocks,
   tables, images, links, and numeric claims (versions, sizes, counts) in
   parity with English. Do not silently omit sections.
3. Recompute in-page anchors and relative links if headings or file locations
   moved, and check that the language selector and back-links still resolve.
4. Record the new English source commit in each translated page's footer and
   in the table above.
5. Ask a native speaker to review the locale, prioritizing `pcm`, `ar-EG`,
   and any page whose terminology changed. Until then, translations are
   machine-assisted and structurally validated, not native-approved.

Consistent technical terminology: product and UI names (Chipmunk, Apple
Intelligence, MiniChips, Artifacts, Device Link, oMLX, and so on) stay in
English across all locales; commands, flags, paths, and identifiers are never
translated.

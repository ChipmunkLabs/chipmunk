# Chipmunk user guide

[Project overview](../README.md) · [Mac release and recovery](Mac-release.md) · [Coding workflow](Coding-real-task-guide.md) · [iPhone companion](../Phone/README.md)

## Building and running the macOS app

Build with full Xcode selected. The package targets macOS 13 or later.
The local 1.0.0 (100) candidate was built on Apple silicon with Xcode
27.3 and Swift 6.4.4. See the [Mac release guide](Mac-release.md)
for tested systems, privacy boundaries, installation and rollback.

```bash
swift build
swift test --skip ZZDesignCompareTests
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' ./Tools/make-app.sh
open .build/out/Chipmunk.app
```

To try Chipmunk with an empty, temporary library, quit the app and use
`open -n .build/out/Chipmunk.app --args --temporary-library`. Quit normally
to remove the temporary files.

On a new Mac choose **Use on-device model** when available, or choose
**Local server** to connect to oMLX, Ollama or LM Studio. The
[Apple system model](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel)
needs macOS 26 or later, a supported Mac, Apple Intelligence and its
language assets. The server option works independently. Choose a model
under the composer. Chipmunk starts without an account or provider.

### Model choices

| Model source | Where to choose it | Where it runs |
| --- | --- | --- |
| Local models, including Qwen | Settings → Local models → Local server. Choose oMLX, Ollama or LM Studio, connect and select a model below the composer. | The server at the selected loopback address. |
| Apple Intelligence | Select Apple Intelligence directly in the model picker (or Settings → Local models). Available only on supported Macs. | Apple’s on-device system model. |
| Cloud APIs | Settings → Cloud models. Connect OpenAI, Anthropic, Gemini or Grok with your own key. | The chosen provider, after you review a single request in regular chat. |

Both local options work with regular chat, Chip, MiniChips, Code Review,
Schedule and memo drafts. Chip has its own model selector. MiniChips can
use different models available through the current local provider. Switching
the workspace’s local provider preserves Chip’s saved conversations and drafts
separately for each provider. Use Chip’s options menu to start or reopen a
conversation. MiniChips save room histories, the selected room and drafts;
interrupted work is marked stopped rather than repeated. Cloud requests are optional and may incur API charges.
There is no automatic switch to a paid provider.

Apple documents [no per-request charge for its on-device model](https://developer.apple.com/videos/play/wwdc2025/360/)
and [no service request limit for that model](https://developer.apple.com/videos/play/wwdc2026/319/).
This is not a promise of unlimited context, speed or concurrent usage:
Chipmunk checks system availability and surfaces unsupported language,
context-window, busy/rate-limit and interruption errors. Its built-in
Apple route is on-device, not Private Cloud Compute or a hosted model.

### Workspace

**New chat**, **Chip** and **MiniChips** stay at the top of the sidebar.
**Artifacts** starts pinned. Open **More** to find the unpinned tools.
Select **Customize sidebar** to check the destinations you want in the
sidebar, and drag or use the move controls to reorder them. Select Done.
The same workspace tools are available in **Settings → Sidebar**; toggle
their visibility and use the up/down controls to move them.
The layout is saved on this Mac. More remains available to customize even
when all optional tools are visible.

<p align="center">
  <img src="images/more-preview.png" width="250" alt="More with only unpinned destinations and the customization action" />
  <img src="images/sidebar-customize-preview.png" width="258" alt="Inline sidebar editor with checkboxes, reorder controls, drag handles and Done" />
</p>

Press **⌘N** for a new chat, **⌘F** to find text in the current conversation,
**⌥⌘F** to search the workspace, or **⌘K** to find a
command. Open **Settings** using the gear at the bottom or **⌘,**.
**Sections** contains projects and standalone conversations. Use **New section**
to make a group, then its create-project or move-project actions. Move an
existing project using its options menu or drag it into a Section. Projects
without a section remain in the **Unsectioned projects** group inside Sections.
Move a standalone chat via its options menu. Each Section's expansion,
name, project and standalone chat membership are saved. Removing a Section
only ungroups its projects and chats; it never deletes them.

A chat has one normal sidebar location. Archived or Pinned takes display
priority; otherwise a project chat follows its project into its Section or
Unsectioned projects, a standalone section chat follows its Section, and the
rest appear in Recents. Section moves never modify project folders, cloud or
plugin policies, models, conversations, or drafts. A legacy index migrates a
project only when all its persisted chats explicitly shared one old Section;
ambiguous projects are left unsectioned. Search opens the relevant group.

<p align="center">
  <img src="images/sections-preview.png" width="280" alt="Synthetic chats organized under Pinned, Sections, Projects and Recents" />
  <img src="images/menu-bar-preview.png" width="338" alt="Menu bar panel with model status, workspace shortcuts, usage and desktop Chip controls" />
  <br /><sub>Example sidebar organization and menu bar panel, using disposable synthetic data.</sub>
</p>

Open **Help → Chipmunk Help** for a searchable guide. The Workspace menu
assigns **⌘1** through **⌘9** to Chat, Chip, MiniChips, Artifacts, Plugins,
Code, Code Review, Schedule and Mac Link. The chat menu lets you pin,
archive or export Markdown. Search matches message text and titles.
Open a match to jump to it. In a conversation, press **⌘F**, type a literal
term, then use **⌘G** / **⇧⌘G** or the find bar to move between matching
messages. The result is one excerpt per matching source message, not one per
occurrence. Close Find to return to normal live scrolling. Press **⌥⌘F** or use `/find` to search the saved
workspace across chats, artifacts, current-provider Chip history, MiniChips
rooms and scheduled tasks/results, entirely locally. Results open matching
items or the parent room; up to 12 results per area, with recent context
bounds (40 messages per Chip thread, 25 team tasks per room). Personal
notes are not searched. Drafts are stored separately for each chat.
Use **Edit as new** to turn an earlier question into a new draft.

In regular chat and MiniChips, type **@** at a word boundary or **/** at
the start of a line. Use ↑ and ↓ to navigate, Return or Tab to choose, and
Escape to dismiss. By default, Return or ⌘Return sends a draft, and
Shift-Return adds a line. If you choose Command + Return in Settings, only
⌘Return sends, and Return adds a line when no suggestion is open.

| Shortcut | What it does |
| --- | --- |
| `@file` / file button | Preview a UTF-8 text/log/Markdown file, selectable PDF text, or local PNG/JPEG OCR. Up to 64 KB extracted text, 16 MB PDF/image, 30 PDF pages, 16 megapixels. In a linked local project the picker opens there. |
| `@artifact`, `@diff`, `@reply` | Preview text from an artifact, the selected diff or the last regular reply. Choose **Insert quote** to include it. |
| `@Scout`, `@Sage` | Mention a teammate in the team room. Choosing one in regular chat copies the draft into MiniChips for review. |
| `@GitHub`, `@Slack`, `@Gmail` | Open a plugin to connect or search. The other plugins work the same way. |
| `/plan`, `/explain`, `/tests`, `/fix`, `/summarize`, `/rewrite` | Insert an editable prompt. |
| `/review`, `/compare`, `/artifact`, `/schedule` | Open the relevant tool. Type a complete command like `/schedule Give me a practice problem` and press Return to prefill the task editor. |
| `/code`, `/scratch`, `/mac`, `/search` | Open Code, Scratchpad, Mac Link or a Brave Search preview. |
| `/new`, `/chat`, `/chip`, `/team`, `/plugins`, `/settings` | Navigate or start a new chat. |

The **Saved prompts** bookmark button opens your local collection of
reusable request templates. Create a named prompt, or explicitly save the current
draft as one, and add fields such as `{{topic}}` and `{{audience}}`.
Choose a saved prompt, fill in the fields, preview the completed text,
and insert it after the current draft. Then edit or send as usual. Repeated
fields reuse the same value; inserted values are literal, never recursively
expanded. Each library supports 64 templates, 16 KB per template, 8 variables
and up to 64 KB of completed draft text. Names are unique. Edit, delete, or
search your collection without a model. Variables are not saved separately,
and no prompt becomes a hidden instruction, automatic skill, tool approval or
scheduled action. The library backup contains your saved prompt text along with
your chat index; restored prompts remain local and inert. Prompt templates do
not synchronize to a paired device. If you insert their text into a draft, it
has the same history, synchronization and provider-disclosure behavior as any
other draft you write.

Review file contents before inserting them. Sending a regular chat or
MiniChips message saves the quoted text with the message. A folder link
doesn’t grant the model ongoing access to that folder.

### Chip

Open **Chip** in the sidebar or use **⌥⌘C** while Chipmunk is active to
open a floating panel. The Mac menu bar also opens the panel. You can
hide its icon under **Settings → Menu bar & Chip**. Both views share the
selected saved conversation, with its own local model selection. The polished
menu bar panel shows current local model route/selection and connection or
working status. Open the main workspace or Floating Chip; shortcut tiles
open New chat, Chip, MiniChips, Code, Stats and Schedule. The footer links
to Scratchpad, Device Link and Settings. When model setup or reconnection is
needed, **Model settings…** opens Local models directly. The usage summary
shows recorded requests over the last 24 hours and remaining requests only
when you enabled Chipmunk’s local cap; select it to open Stats. Desktop Chip
can be toggled, hidden for 30 minutes, shown again or opened to its current
task. Opening this panel does not run inference or a connection check, and
it does not display keys, endpoint addresses or account identities.
The model picker is at
the upper right in the workspace and at the bottom of the panel.

Chip replies in bubbles. The smaller Chip above the conversation turns
toward the pointer and stays centered. Reduce Motion disables the turns.
Try **Coach** for step-by-step hints, **Quiz me** for one question at a
time, or **Brainstorm** for alternatives. You can also ask for a hint
in Chat mode. Chip asks for a single guiding question and waits for your
attempt. Responses depend on the selected model. Check important answers.

Choose **Ask Chip** on a reply, artifact, diff or scheduled result to
attach a removable excerpt. The clipboard button attaches copied text
only when clicked. Chip gets the excerpt when you send the message.
The limit is 32 KB per attachment. **Continue in chat** quotes a reply
in a regular draft. **Save** makes a copy in Artifacts.

Chip stays out of regular Recents. Closing the panel and quitting preserve
its local history and drafts; use the options menu to reopen a conversation
or start a new one. Histories remain separated by provider. **Clear
conversation** explicitly clears the selected thread; resetting the library
clears its Chip history. Saved histories are included in a library backup.
Copies saved elsewhere follow the retention rules of their destination.

### Artifacts

Open **Artifacts → New artifact** to start a Markdown document, checklist
or code file. In a regular chat, use the overlapping-squares menu beside a
completed answer to save the full response or just one code block.

Use **Edit** for native text editing, **Split** for resizable source and
preview side by side, or **Preview** for reading. Preview is native; it does
not execute HTML, JavaScript or code. **Find** locates literal text, optionally
matching case, and **Outline** navigates Markdown ATX headings outside fenced
code. In the collection, combine type, project and pinned filters and sort
by recent edit, title or oldest edit. **Move to project** changes organization
only; it grants no folder or model access. Unfiled includes removed projects.
**Organize tags & links…** saves up to 12 distinct local tags (40 characters,
128 bytes each), searchable in the collection and selectable as a filter.
Choose up to 12 other artifacts as directional links. The editor’s **Related**
menu opens linked items or shows backlinks to this item; missing destinations
remain removable in the organizer. Links only navigate saved local artifacts.
They do not copy content, become model context, or grant folder access. A full
library backup preserves this metadata, but portable single-artifact files,
text/PDF/CSV exports and paired-device projections omit tags and link IDs.

Edits autosave. Use **⌘S** to keep a version, then open **History** to
compare and restore. A restore keeps the preceding draft in history.
The library holds the last 25 versions of each artifact, with up to
256 KB of text per artifact. You can pin, search, duplicate or export an item.
In an artifact’s options menu choose **Export text…** to save the current
body as a conventional Markdown or code file. **Export portable artifact…**
creates a separate `.chipartifact` file for moving a single artifact between
libraries. Its current title, kind and text are always included; saved versions
and copied source notes are opt-in. The copy is not encrypted. Choose what
is included before exporting and keep sensitive copies private.
**Export reading PDF…** creates a native paginated print-style PDF (letter
pages, up to 512 pages or 24 MB) containing the current title and text.
Markdown markers/code remain text, not a full rich-document rendering.
Copied source notes are opt-in; the PDF is unencrypted. Existing artifact
history and the editable source remain unchanged.

In the Artifacts collection choose **Transfer → Import portable artifact…**, select a portable file, and
review its type, size, body excerpt and number of versions/sources. Confirm
**Import as new artifact** only when ready. Import uses new artifact, revision
and copied-source IDs and never overrides an existing artifact or restores
project links, pins, permissions, or accounts. Invalid, corrupted, unsupported
or oversized copies (16 MB file limit) are rejected. Imports wait for pending
artifact changes and suggestions to finish. This new workflow is part of the
current implementation and awaits combined-candidate qualification.

For a coherent group of documents, filter the Artifacts collection and
choose **Transfer → Export artifact packet…**. Explicitly check 2–20
documents; preview current text and optionally include saved versions, copied
source notes or links between checked documents. Each option is off by
default. Review any included revision and source text before choosing a
location. The unencrypted `.chippacket` (16 MB limit) contains only those
portable document copies and optional packet-local relationship numbers.
It omits original local IDs, tags, pins, project membership, credentials and
permissions; it is not a project backup or live collaboration link.

Choose **Transfer → Import artifact packet…** to inspect the full manifest,
current/revision/source text and internal links. Confirm **Import all**
to create fresh unfiled artifact/revision/source identities. Relationships
remap only between those new copies, not existing artifacts or outside
documents. A single archive transaction imports every item or none; damaged,
unsupported or oversized packets, stale saves and storage failures leave
the current library unchanged. No content runs or sends automatically.
A digest detects accidental corruption, not authenticity.

A local model can suggest edits. To focus on just part of a document,
highlight it in Edit or Split and choose **Edit selection**. The pinned
selection is previewed in the request area. **Suggest selection** sends only
that selected text and the explicit request (not the remaining body or source
notes) to the configured local model. If the artifact has changed, select again.
Review the proposed full diff and exact selected replacement, then choose
**Apply changes** or **Discard**. Apply preserves earlier drafts and source
notes in the same atomic save. Clearing selection scope restores the
whole-artifact editing option. Model suggestions never run code.

Checklist previews show completion progress and All/Open/Done filters.
Clicking a checkbox updates exactly that marker on the captured revision;
fenced code is not interpreted as tasks. The original draft and updated
state are saved together in version history.

In the artifact options menu, **Tables** opens a recognized pipe-delimited
Markdown table for native cell editing, or inserts a new one from scratch or
a CSV. Supported tables use enclosing pipes and a Markdown delimiter row;
cells contain single-line Markdown source text, not evaluated formulas.
Choose active rows/columns to add or remove, set alignment, preview the
serialized source, and explicitly apply. Only that table is replaced; unrelated
Markdown stays unchanged. CSV import uses the local reviewed text reader
(up to 64 KB); tables permit 12 named columns, 200 data rows, 4 KB per cell and
80 KB serialized table. Multiline, malformed and outer-whitespace cells are
rejected. **Export CSV…** quotes all cell source values and prefixes common
leading formula markers with an apostrophe (including negative numbers), so
exported text may differ from the literal cell value; it is not an evaluated
spreadsheet or absolute guarantee about how every other application imports
CSV. File and table edits never run code, invoke a model, or contact a service.

Use the memo tool to turn one to six approved notes into a draft with numbered
references. **From Artifacts** or **Add files…** stages local copies. Select
multiple text files, text-selectable PDFs, or supported PNG/JPEG OCR images;
review each extracted text and explicitly include it. A failed extraction is
shown separately, not silently omitted. No original file is uploaded. Up to
64 KB extracted per file, 80 KB total source text and names, and 8 KB of
brief text; the underlying PDF/image extraction also has page and size limits.
Reorder included sources before drafting to control the assigned numbers.
Use **Create outline** without a model or explicitly **Draft memo** using the
configured local route. Each saved memo retains exactly those approved
source snapshots and extraction labels, not live document links or original
files. **Sources** opens line-by-line numeric citation review with direct
navigation to the cited source copies; missing or out-of-range numbers are
flagged. A valid number does not prove the claim or identify a PDF page.
Read the source, check OCR if applicable, and verify the claim yourself.
Use the team review action to prepare a MiniChips draft, optionally
including copies of the sources. You can save the feedback to Artifacts.

The library backup includes artifacts and their saved versions. The
original library stores them under `Workspace/artifacts.json`.

**Personal notes** in Chip lets you explicitly save up to 4 KiB of context
per local provider and choose to include it in one next reply on this Mac.
It is not mined automatically from chat, not shared across providers, and
linked-device requests cannot grant inclusion. The one-use switch resets
on editing, switching, or relaunch. Clear the notes separately; ordinary
conversation Clear retains them. A complete library reset removes them,
and an exported unencrypted library backup can include them.

### MiniChips

Open **MiniChips** using the monochrome acorn in the sidebar to work
with Scout (investigator) and Sage (reviewer).
Use **+** to add a teammate, or open a direct message and click the sliders
to edit a name, role, instructions, badge or model. When creating a
teammate, start from an editable role preset (investigator, reviewer,
implementation planner, editor, teacher, or coordinator) or define your
own. A teammate can follow the chat model or use a specific model from
the Local API.

In **Team room**, try `@Scout investigate this failure. @Sage check the diagnosis.`
Mentioned teammates respond once each in the order you name them. With no
mentions the whole team responds in roster order. Each person sees the
earlier answers for that task. The reply arrow lets you quote a specific
answer and send it to a teammate. **Stop** cancels the rest of the handoff.
Retry continues from the first unfinished response. In ordinary sequential
handoff, unfinished turns may use a teammate’s current profile and model
selection if changed since the original send. Earlier completed turns are
retained; inspect per-turn model metadata rather than assuming identical
conditions.

For independent perspectives, choose **Team review** in the team room:

1. Select at least two available contributors in the desired order.
2. Optionally choose a different teammate as the final synthesizer.
3. Review the named recipients, apply the plan and enter your task brief.
   The plan overrides @mentions in the brief, so only the chosen recipients
   receive it.
4. Send explicitly. Each contributor receives only the current brief and any
   owner-selected quoted reply, not earlier room history or other
   contributors' answers.
5. If you chose a synthesizer, it receives the completed independent
   contributions and is asked to identify agreement, disagreements,
   outstanding risks and concrete next steps. Long reports are excerpted
   with explicit truncation notices.
6. Inspect the completion status. **Copy task report** or **Save task
   report** preserves the brief, named contribution, model, state and actual
   answer for each teammate. Incomplete work is labeled rather than
   represented as consensus. The full replies remain available in MiniChips.

A configured plan is saved with the team draft; it can be edited or cleared
before sending. Private rooms do not inherit it. A linked phone cannot send a Mac-only review plan; the owner confirms and
sends the structured plan from MiniChips on the Mac. Stop, pause and
retry preserves completed contributions. For a structured review, retry
requires each unfinished teammate’s original profile and resolved model,
so changed roles, instructions or model choices require restoration or a
new review. MiniChips
model turns do not autonomously access files, invoke tools, send messages
or perform external writes.

Direct messages and team conversations have separate histories. Profiles,
sent messages, room selection, team review plans and drafts are saved in
`~/Library/Application Support/Chipmunk/MiniChips/team.json` in the
original library. MiniChips stay outside regular Recents and are included
in full library backups. Removing a
teammate deletes their direct messages and keeps their shared contributions.
Tasks use the local model while the app is open. Interrupted work waits
for you to retry after relaunch. Pause a handoff before the next turn or
disable a teammate in their profile. Sending a review to Code prepares
an editable instruction. You choose the target file and approve the diff.

### Code

Link a local project and open **Code**. Find a text file, inspect Git
changes, or send a selected change to Code Review. **Git history** inspects exact local commit IDs and committed diffs without changing refs or the working tree; copy a full object ID or a bounded comparison summary with paths, not source text. **Project Search** locates source text and symbol outlines in the approved folder. The file browser
skips hidden entries and symbolic links and limits previews to 256 KiB.
A scan can stop at 12,000 files or 40,000 entries.

**Ask** lets you review one to six files (48 KiB total) before asking a
question. For multiple files the local model first selects from the
numbered names you approved. The Mac checks the selections and file
versions before sending any text. You can inspect the sources used
and choose whether to quote the answer in a chat.

Use **Edit** to prepare a change by hand or with the local model.
Inspect the line diff and approve that single edit within five minutes.
Changing the file or project invalidates the proposal. Undo opens another
review while that undo is available. Keep your own source-control history.

**Run checks** shows the executable, arguments and working directory
before approval. Available commands depend on installed tools and include
`swift test`, `npm test`, `python3 -m unittest discover`, `cargo test` and
`go test ./...`. The runner has a 120-second limit and a 256 KiB output
limit. **Choose a test by name** filters Swift, Python, Rust and Go
checks using a plain test or suite name. Manual filters may match multiple tests.
In the test catalog, selecting a conventional synchronous Python unittest
uses an exact file/class/method harness and matching source-bound receipt.
Check the runner output for the number of tests that matched.
**Only run checks in trusted projects.** Project code runs with
your Mac account’s permissions and may write files or use the network.
Inspect the output and exit status in Activity. The saved history contains
up to 200 summaries. Full process output is temporary.

### Code Review

Connect **GitHub** in Plugins or Code Review. Use the signed-in GitHub
CLI or GitHub’s read-only MCP server with a personal token. Access to
private repositories depends on the selected account and permissions.
Choose **Find a PR** to search, or enter a GitHub.com PR link or
`owner/repo#123` and choose **Load PR**. A pull request in plugin search
can also open directly in Code Review. **Paste diff** and **Compare**
work without GitHub or a model connection.

Choose **Unified** or **Split** to inspect line numbers and changed
characters. Expand folded context, find text, or use **⌥⌘[** and **⌥⌘]**
to move between changes or matches. Use the bubble beside a line for a
local note and **Viewed** to track progress by file.

Select a file or the whole patch, choose a local model, optionally add a
focus and click **Review**. The model receives only the selection, relevant
notes and focus. Results stay in memory until you replace the review, use
reset the library or quit. Code Review never posts to GitHub or applies an edit.
The viewer accepts up to 1 MiB, 60,000 lines and 1,000 files. The selected
text, notes and focus for a model request must fit within 96,000 bytes.

### Schedule

Connect a local model, then choose **Schedule → New task**, customize a
template or click the calendar beside a sent prompt. Choose **Once**,
**Daily**, **Weekdays** or **Weekly**, search for a time zone and check the
next run. Each task is pinned to a local provider and model. The guided setup reviews the goal, source permission, cadence, time zone,
quiet hours, model and next occurrence before you explicitly create the
task. You can also use the advanced editor. Use **Task options** to add
quiet hours, an expiring preference or one selected source.

A source can be an artifact or one text file up to 24 KiB inside a linked
local project. The first run saves a baseline. Later runs compare snapshots
and report **Any change** or **New blockers**. A one-time task with a new
source only establishes a baseline. Review the evidence in Results before
asking MiniChips to investigate. Scheduled prompts have no plugin access,
posting rights or permission to run project commands.

- Chipmunk must be running and the Mac awake. The main window can be closed.
  The app checks every 15 seconds and on wake. An overdue task catches up
  once, then resumes its normal cadence.
- The schedule keeps its original time zone. On a daylight-saving change a
  skipped time moves to the next valid minute and a repeated hour runs once.
- A busy model delays the task. A missing model or a different Local API
  leaves it waiting. Edit the task to choose another server or model.
- **Run now** keeps future runs in place. **Stop** interrupts only the active
  run. Use the task menu to pause future runs, edit, duplicate or delete.
  An interrupted run stays in Results and can be retried manually.
- **Results** keeps the latest 60 runs, including errors. Copy a result,
  save it to Artifacts, ask Chip or the team, or continue in a chat draft.
  The sidebar badge counts unread results.

Chipmunk keeps up to 64 tasks with prompts up to 32 KB. A run stops after
five minutes or 128 KB of output. Tasks and results are saved locally in
`~/Library/Application Support/Chipmunk/Workspace/schedule.json`.
Deleting a task also removes its results. No background service is installed.

### Plugins

Open **Plugins**, choose **Connect** and follow the service's setup guide.
After connecting, search from the same page or use the puzzle piece in a
regular chat or MiniChips. Select individual results to copy or add to a
draft. You can edit the excerpts and source links before sending.
Brave Search offers temporary links and snippets only.

For a project, grant access to that specific connection before searching.
Open **Permissions** to check tool inputs, destinations, limits and
grants for every project. Revoke a grant here from any workspace.
Pause, disconnect or revoke access from the plugin menu. Active requests
are canceled on revocation. Data already sent to the service stays subject
to its policies. The clock shows recent activity without the search text.

| Service | What you can search | Connection and supported reviewed actions |
| --- | --- | --- |
| [Gmail](https://developers.google.com/workspace/gmail/api/guides/configure-mcp-server) | Email threads and latest message previews | Search with the Gmail MCP OAuth client and `gmail.readonly`. An existing manual token with compose and same-token mailbox-profile/readback access permits draft creation; an existing send-and-read token with profile access permits a single-recipient email. |
| [Slack](https://docs.slack.dev/ai/slack-mcp-server/connect-to-harnesses/) | Messages in public channels; optionally permitted private channels and DMs | Search with an MCP-enabled Slack app and `search:read.public`. To post a standalone message, use an existing user token with `chat:write`, channel-read permission and `channels:history` (public) or `groups:history` (private) for exact readback. You must already belong to the non-shared destination channel; private access must be enabled for a private channel. |
| [GitHub](https://github.com/github/github-mcp-server/blob/main/docs/remote-server.md) | Issues and pull requests | Use the signed-in [GitHub CLI](https://cli.github.com/manual/gh_auth_login) or a personal token for read-only search. Reviewed issue creation and issue/PR comments require the authorized CLI login and suitable repository access. |
| [Linear](https://linear.app/docs/mcp) | Issues by title or description | A key with team read and issue-create access allows a reviewed new issue for that team. Use read-only access for search only. |
| [Sentry](https://docs.sentry.io/api/events/list-an-organizations-issues/) | Errors in a Sentry organization | Enter the organization slug and a token with `event:read`. A reviewed issue comment also requires an identifiable user or service-account token with existing `event:write` or admin access to the connected organization's issue. |
| [Context7](https://context7.com/docs/search-api) | Library docs and code examples | Create a [Context7 API key](https://context7.com/dashboard); search only. |
| [Brave Search](https://api-dashboard.search.brave.com/documentation/services/web-search) | Public web pages and links | Enter a Brave Search API key. Review the query and potential cost before searching; search only. |

**Browser sign-in.** Gmail and Slack require a registered app. Copy
`http://127.0.0.1:53682/` from the setup sheet into the app's redirect
URLs, then enter the client ID and secret in Chipmunk. The browser returns
to a temporary listener on this Mac. You can also paste a user access
token issued for that service's MCP server. To include private channels
and direct messages in Slack, grant `search:read.private`, `search:read.im`
and `search:read.mpim`, allow private search when connecting and opt in
on the search sheet. Your organization can restrict access.

**What leaves the Mac.** Connecting checks the GitHub CLI login or the
provider's available MCP tools. Sentry, Brave and Context7 check keys on first
search. The selected service receives your search terms and filters.
Chipmunk does not automatically send the chat draft or history to a plugin.
Only you can start a search; the selected service gets the approved terms
and filters. The selected model receives the excerpts if you send the edited draft; a
cloud route transmits them to its own provider. Search remains read-only.

To perform a supported write, open the service action in Plugins, choose the
project, grant that specific action and connect the authorized account. Enter
the exact destination and content. Review the verified account, target,
audience, title/body and operation before choosing the separate one-time
confirmation (within five minutes). The external service receives the
reviewed action content. The grant can be revoked; it never grants automatic
writes or expands provider-side credentials. After execution, use the
verified provider receipt and read-back, where available, to confirm
the outcome. Gmail sends are checked against the Sent record. An uncertain
result is not a failure guarantee; never repeat it without checking the service.
Each write form owns its exact one-use review; another sheet cannot confirm
or discard it. Private receipt identifiers and links are visible only in
the original project and exact live connection grant, and are evicted when
that scope changes. The durable Activity receipt is redacted metadata only.
Gmail draft/send readback verifies the exact decoded single-recipient UTF-8
plain text, subject, mailbox and expected Drafts/Sent label; ambiguous JSON or
MIME, attachments or alternate routing are not verified equivalents. A
malformed response before the dispatch gate is not sent, while a malformed
post-gate receipt remains uncertain. See [provider write receipts](Provider-write-receipts.md)
for the full contract.

The original browser sign-in scopes remain search-only. Use the owner-provided
token or authorized CLI with the necessary existing service permissions;
Chipmunk does not silently request additional access. Writes outside the
specific table actions are not supported: no bulk or multi-recipient email,
attachments or reply-all; no Slack direct messages, shared-channel posts or
thread replies; no GitHub PR review submission, merge or repository edits;
no general Linear or Sentry edits; no arbitrary tool/HTTP writes.
Live external-account testing of the expanded write set remains outstanding.

**Saved connections.** Credentials stay in memory unless you select
**Remember this connection in Keychain**. Choose **Unlock** after
relaunching. GitHub CLI handles its own login. **… → Disconnect**
cancels searches, clears previews and removes the saved Chipmunk
credential. It leaves copied text, drafts, sent messages and the service's
account permissions unchanged. Revoke provider access in that service's
settings if needed.

### Mac Link

Use **Mac Link → Single item → Share from here** for the existing
single-chat or artifact grant. Choose read-only unless you want the
other Mac to submit a local prompt or edit the shared document.

**Host workspace** is a separate, broader grant for a trusted Mac or
the native iPhone companion. It requires an explicitly matched
fingerprint, one-time invitation and an explicitly selected access grant: Coding
Monitor (redacted coding activity and separately approved exact shares only),
full read-only, or full control.
The host listens only on loopback; the other device needs a private
connection supplied by the owner. Open **Join workspace** on another
Mac or build the separate iPhone companion from the [Phone project](../Phone/README.md).
Physical-device installation and pairing remain unqualified; the iPhone
build currently requires owner-managed signing/provisioning for a real device.
The host must stay awake and open. Read-only devices see the workspace
but cannot mutate it. Control devices can create chats, projects,
artifacts and schedules, send local prompts, edit artifacts and manage
supported existing records. File edits require a separately offered,
complete diff; connections, credentials, raw files, cloud billing
and OS permissions remain on the Mac. The client reconciles a lost
acknowledgment by operation ID instead of silently resending.

See the [single-item Mac Link guide](Mac-Link.md) and
[workspace device guide](Workspace-Device-Link.md).

### Scratchpad and Desktop Chip

Press **⌥⌘V** to open Scratchpad, paste text and select the part to change.
Type an instruction or choose a local rewrite. To dictate a command,
enable voice and hold the microphone button for up to 20 seconds.
[On-device speech recognition](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition)
and macOS microphone and speech permissions are required for voice.
Inspect the transcript and diff. Apply the edit, undo it or press **⌘.**
to stop. Save to Artifacts to keep a copy. Scratchpad controls its own text
and cannot dictate into other apps.

Turn on **Desktop Chip** in **Settings → Menu bar & Chip** to see a small
rounded plush-style, full-body chipmunk that reflects current activity and opens the relevant
workspace. Drag to move it. Choose Pixel (the original sprite) or Plush,
or **Import image…** to add your own static PNG/JPEG pet (at most eight,
each up to 8 MB). The app copies a normalized image into its private library,
never moves or changes the source. A transparent personal image keeps
click-through margins; personal pets have gentle motion and status markers.
Select its size, hide it for 30 minutes or switch it off. Decision sounds
are optional. Existing Pixel choices remain Pixel.

<p align="center">
  <img src="images/desktop-chip-plush-preview.png" width="540" alt="Plush desktop mascot activity states" />
</p>

### Custom local plugins

In **Plugins → Manage custom plugins…**, add a name and an already running
HTTP loopback MCP endpoint with an explicit port, such as
`http://127.0.0.1:3000/mcp`.
The loopback endpoint path must use printable ASCII without percent escapes
or backslashes, and must not contain dot or dot-dot path segments. Paths
that URLComponents would implicitly percent-escape, including Unicode
paths and combining marks attached to delimiters, are rejected before
installation. This preserves the exact endpoint across save/reopen; use a
plain ASCII route such as `/mcp`.
Discover tools. Inspect the untrusted tool
description and full advertised schema. For simple schemas Chipmunk creates
typed text, number, integer, Boolean and choice controls; optional fields can
be omitted. Advanced schemas and extra parameters can use raw JSON. The app
checks supported shape constraints; the server is responsible for complete
JSON Schema validation.

For advertised server resources, choose **Browse server resources (text only)**
and select Resources or Templates. The simple template subset accepts manually
entered variables and shows the exact percent-encoded opaque resource URI for
a separate scope grant and one-use read review. Chipmunk does not directly
open that URI, fetch links, invoke a model or insert resource text automatically.
Unsafe advertised labels and schema metadata are withheld as exact descriptors,
not rewritten; ordinary joined-language text and emoji remain available.
See [reviewed custom MCP workflows](Custom-MCP-workflows.md) for the full
supported subset and the inert local developer starter.

Save a named profile to reuse a tool in its current workspace or project scope.
A profile pins the exact server, tool and advertised descriptor digest.
Optionally save only **non-secret** argument templates (plain JSON in this
Mac's private workspace file). Saved profiles are not standing permissions:
after discovery, explicitly enable the matching profile for this session,
then select its template. Restored profiles always start disabled. A project
call needs a matching enabled profile; local-only projects block custom MCP
discovery and invocation because a loopback server can forward data elsewhere.
Revoke the profile at any time, or remove it from the library.

To share a custom plugin, choose **Export a data-only plugin manifest** and
select up to 24 profile templates. Review the exact canonical `.chipplugin`
JSON, then choose a save location. Only the server's local name and loopback
endpoint, and selected profile names, tool names and schema fingerprints are
exported. Arguments, project IDs, grants, receipts and credentials are not
included. **Import .chipplugin…** lets you choose a regular local file, review
its exact metadata under the current scope, and explicitly install a new
definition and disabled templates. Imports never replace an existing name,
read or launch a program, discover tools, or enable calls. Discover the running
server and review each matching profile afterward. This is Chipmunk's
data-only format, not a standard MCP server bundle or remote connector.
**Forget discovered tools** clears the cached catalog and session
enablements without contacting the server; **Revoke all in scope** disables
all of the current project's enabled profiles.

Every invocation, including a server-advertised read-only tool, requires a
fresh review of the exact canonical arguments, scope, tool and destination.
Chipmunk rechecks the complete descriptor in a new bounded discovery,
revalidates current project/profile permission, and saves a metadata-only
receipt before the call is dispatched. There is no model or automatic tool
execution, and a result is never automatically added to chat. After a
successful tool response from a regular chat, explicitly select text blocks
(up to 16 KiB total), review the exact line-by-line quoted draft addition, and
choose **Add to draft (do not send)**. This is available only in the original
chat with unchanged project scope, discovery, applicable session profile and
draft. No linked resources, images or other rich content are fetched or
inserted. Untrusted server text remains quoted data, not instructions.
MiniChips results can be copied manually. Cancelling sends a best-effort
protocol cancellation for the exact active call, but cannot reverse server
effects.

**Recent call receipts** records up to 200 calls across launches, with
opaque plug-in/project IDs, reviewed tool name and descriptor fingerprint,
time and outcome. Arguments, response bodies, endpoints, keys and secrets
are not recorded. Interrupted dispatches become uncertain; no call is
automatically retried. A failed audit write or damaged journal blocks
further calls until repaired. Clear receipts removes this app's metadata
only, not anything sent to the server.

Custom plugins support bounded streamable HTTP JSON or finite SSE responses,
up to five complete catalog pages, 100 tools total, and 512 KiB of catalog
descriptors. Redirects, legacy SSE endpoints, arbitrary HTTP headers,
stdio/subprocess launchers, provider credentials and remote endpoints are
not supported. Endpoint and descriptor pinning do not authenticate the
local server process or prove a tool behaves as advertised. Install and run
only a trusted local server. Definitions, profiles and receipts are local
workspace files outside portable chat backups; restore never grants access.


### Native Calendar and Reminders

In **Plugins → On this Mac · Calendar & Reminders**, choose the Apple app and
click **Connect…**. Chipmunk does not access EventKit at launch or connect
automatically. macOS requires full Calendar or Reminders permission to read
items, so approve it only if you want this native integration. The app lists
destination names and sources after connection, not all of their items.
Select one calendar or reminder list and a range of up to 31 days. Review
up to 100 overlapping calendar events or incomplete reminders due in that
range. Notes, attendee lists, locations and undated reminders are not read.
Explicitly copy selected summaries as quoted local clipboard text if needed.

From a regular chat, select exact items and choose **Review selected items
for chat draft…**. Review the exact quoted draft addition and locally shown
source/range, then choose **Add to draft (do not send)**. Only the selected
titles and displayed times enter the draft (not calendar/list/account names,
source IDs, notes, locations or attendees). The original chat, project,
query snapshot, destination, range, and unchanged draft must match. No model
request occurs; a later cloud send still requires the standard separate
exact-content cloud review. This review is one-use and memory-only.
MiniChips keeps the manual clipboard workflow.

With one future timed item selected and a ready local model, choose
**Prepare local scheduled-task draft…**. Review the exact prefilled
minute/time zone and local model/route. By default only the item's timing
is reused; you may explicitly opt in to include its quoted title and time as
prompt context. Opening the existing task editor creates only an unsaved,
once, paused draft with no EventKit permission, source IDs or file grants.
Nothing runs or saves from the agenda panel. Finish the separate scheduler
review if you deliberately want to save or enable it later. All-day or
past items have no automatic timing handoff.

To create one event or reminder, choose a writable exact destination, enter
the title and start/end or due time, inspect the destination/source and exact
date/time zone, then approve the creation once. Chipmunk rechecks permission,
the selected calendar/list identity and project before saving. No existing
items are changed or deleted, no attendees or invitations are added, and
there is no automatic submission or retry. A failure after save handoff is
reported as uncertain; verify the item directly before trying again. Calendar
accounts may sync saved data to other devices or shared calendars/lists.

Creation requires a persistent local library (temporary libraries can still
perform selected reads). The review shows the exact minute and UTC offset.
Reminder due dates use local date components, so repeated daylight-saving
wall-clock minutes are not unambiguous and are refused before saving; choose
another minute. Apple's [due date components](https://developer.apple.com/documentation/eventkit/ekreminder/duedatecomponents) require Gregorian calendar and distinguish floating time zones; Chipmunk refuses an unverified floating due date. Calendar events use exact absolute start/end times. Chipmunk
does not add custom alarms; account defaults and OS due-date notifications
may still apply.

Each one-shot approved create holds a single durable local receipt until the
actual EventKit save gate, rechecks the exact selected account/destination,
project/owning chat review generation and OS permission, then reads back
only the identifier of the newly saved event/reminder. The title, calendar,
time zone and scheduled minute must match, without unreviewed extra fields.
A successful local readback is not proof of external calendar synchronization.
No other events or reminders are searched to guess a receipt. The receipt
panel retains only kind, local project/workspace, approval/dispatch/finish
times and outcome; no item IDs, account/calendar/list names, titles or due
dates are stored. Reloading an abandoned record never contacts EventKit or
retries; an interrupted dispatch stays uncertain. Clearing receipts forgets
only this scoped local metadata and cannot undo a save. If uncertain, inspect
the actual Apple app before separately reviewing another creation.

No account tokens, item contents or OS grants are stored in Chipmunk. Forgetting
a connection clears this panel only; revoke Apple's permission in System
Settings → Privacy & Security. Native agenda actions are blocked for a
local-only or invalid project, since selected accounts may sync externally.
Full EventKit access is requested only on click (macOS 14+ full-access
methods; legacy request access on macOS 13). See [Apple's EventKit privacy
guide](https://developer.apple.com/documentation/eventkit/accessing-the-event-store).

### Settings

Click the gear or press ⌘, to open Settings across the entire window. Use
the back button or Escape to return to the previous conversation or review.
Settings search matches names and related keywords. **Appearance** lets you
pick an opaque custom accent or enter a #RRGGBB hex color; the original color
is remembered, and displayed contrast adapts to light and dark backgrounds.

<p align="center"><img src="images/custom-accent-preview.png" width="450" alt="Custom accent with validated hex and contrasting native focus and button styles" /></p>
 The settings are grouped
by function:

| Setting | What it controls |
| --- | --- |
| General | Chat send shortcut, default regular-chat reply instructions, launch choice and live reply following. |
| Appearance | Colors, appearance, theme and app artwork. |
| Sidebar | Optional workspace tool visibility and order. |
| Menu bar & Chip | Menu bar shortcut and optional floating desktop companion. |
| Local models | Apple Intelligence or your local server, model discovery and credentials. |
| Cloud models | Optional external providers and individually reviewed requests. |
| Usage & limits | Recorded request and provider-reported token usage, recent activity and optional local request cap. |
| Privacy & access | Direct access to plugins and project grants, paired devices and scheduled tasks. |
| Storage | Current library size and eligible storage cleanup. |
| Data & backup | Library locations, backups, restore and destructive reset. |
| Help & shortcuts | In-app help, the build version, and shortcuts matching your send preference. |

In **General**, choose Return or Command + Return for Chat and MiniChips.
Return still accepts open command and reference suggestions. In Return mode,
use Shift-Return for a newline; in Command + Return mode, Return inserts a
newline and ⌘Return sends. **Default reply instructions** is an optional
regular-chat preference in General, with the actual instructions shown
below it. Default adds no extra style instruction; other selections affect
future regular-chat calls, including reviewed cloud requests. For a
one-off task use an editable prompt or slash command instead. Chip and
MiniChips use their own instructions.

Choose **Continue last conversation** or **Start on a new chat** for the
next launch; starting fresh keeps saved chats and existing drafts. Enable
**Follow live replies** to follow incoming text while you are already at the
bottom; reading earlier messages does not jump you down. Turn it off to stop
automatic following. Restore defaults resets these behavior preferences,
not your chats, accounts or permissions. Conversation text size (Compact through Extra large) and reading width (Focused, Standard or Wide) are device-local presentation choices; they do not change saved messages or model prompts.

Choose **Local models → Local server** and enter a
base URL such as `http://localhost:1234/v1` and click **Save and connect**.
A bare origin uses `/v1`. An explicit base path is used as entered.
The server must support OpenAI-compatible `GET /models` and streaming
`POST /chat/completions` under that path. Chipmunk accepts loopback addresses on
`localhost`, `127.0.0.1` or `[::1]`. On an eligible fresh profile, Chipmunk checks and selects Apple Intelligence
on-device; otherwise connect a local server explicitly. It never imports
oMLX credentials. **Find servers…** explicitly checks the standard loopback model-catalog ports for oMLX, Ollama and LM Studio. It does not install or start a server, send an inference request, use saved credentials, or switch an existing route. Review a result and explicitly choose its address before connecting.

If the server requires a bearer token, enter it in **API key**. By default
the key stays in memory until you disconnect or quit. Use **Choose save
folder** to save it on a local volume. Chipmunk encrypts the file for that
exact API address and stores the encryption key in macOS Keychain. To change
the save location, re-enter the token and choose another folder. **Forget
key** removes the credential. **Disconnect** forgets both the key and the
address and keeps regular chats.

Once connected, click the model below the prompt. When the server lists
reasoning effort levels for a model, select its effort here and click the
model name to open the model list. Chipmunk keeps choices per model until
you switch providers or quit. It sends the selected value as
`reasoning_effort` on sends and retries. Recognized GPT-OSS IDs use low,
medium and high when the server supplies no levels. Models without adjustable
effort show a disabled slider. Chipmunk omits the effort field when there
are no supported levels. General settings contains the optional default
reply instructions for regular chat.

Sending in an existing chat includes conversation context in the request to
the selected server. Suggestions fill an editable draft without sending.

**Cloud models** lets you connect [OpenAI](https://developers.openai.com/api/docs/guides/streaming-responses),
[Anthropic](https://platform.claude.com/docs/en/build-with-claude/streaming),
[Google Gemini](https://aistudio.google.com/api-reference/models), and
[xAI Grok](https://docs.grok.com/developers/rest-api-reference/inference/responses)
with your own API key. Keys stay in memory unless you explicitly choose
**Remember API key in macOS Keychain**. Reconnect explicitly and choose Forget
when you want to remove a key; there is no automatic connection on launch.
The cloud button in a regular
chat opens a preview of the instructions, draft, selected prior messages,
model, account and billing route. The API routes offer requested output token caps (Grok’s reasoning may use
additional billable tokens; Google may report candidate plus thought tokens).
Review the request before sending it once. API usage may cost money.
Your configured local send shortcut and the regular send arrow use the selected local model.
No provider is retried on another route. Hover over a reply’s model name
for usage when the provider reports it. Use **Block cloud models** in
the project menu to disallow cloud requests for that project. This setting
is separate from manual plugin searches.

**ChatGPT plan** is a preview. Browser sign-in, client registration,
[plan permission](https://developers.openai.com/cookbook/articles/sign-in-with-chatgpt)
and a successful request are separate steps. Eligibility for this build
is unconfirmed. The plan route offers no output token cap. Review
[preview limitations](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)
before enabling it. Claude Desktop credentials are never used.

**Appearance** controls System, Light or Dark mode and the accent theme.
Pick the original logo or one of seven holiday designs. The logo changes
throughout the app and in the Dock. Chip’s sidebar icon keeps the monochrome original.
Chipmunk also updates the Finder icon where the app is writable and has
no other custom icon.

**Auto-switch for holidays** follows the Mac’s local date. It uses
December 20–26, December 31–January 2, October 28–31, Easter Sunday,
the first three days of the Chinese lunar year and of Shawwal (Umm al-Qura),
and [Diwali dates](https://www.drikpanchang.com/festivals/lakshmipuja/festivals-lakshmipuja-timings.html)
through 2048. Local observances may differ. Outside these dates the original
logo appears. Turning the switch off restores the previous manual choice.
Picking a logo turns off automatic changes.

**Data & backup → Reset this library** requires typing `RESET` and
confirming. It removes this library’s recognized chats, project assignments,
MiniChips, personal Sections, drafts, reviews, artifacts, activity, tasks and results. It
also clears shared settings and saved keys, disconnects accounts and stops
Mac Link. Other libraries, exported data, project files, GitHub CLI login
and provider-side permissions remain. Review the [data removal checklist](Mac-release.md#remove-the-app-and-local-data)
before uninstalling.

### Projects and folders

Create a project with or without a local folder. Click **Local** or
**Remote** above the prompt to change a folder without creating a project.
Linked folders apply to the whole project, or just the current chat in
Recents. For Remote, use **Connect** to open an SMB share in Finder, sign in
there, then choose a connected device and a folder on it. Remote folders
are required. Finder manages the connection and sign-in.

The original library stores chats in `~/Library/Application Support/Chipmunk/sessions`.
Project groups live in preferences and are included in library backups.
Folder links stay on this Mac.
Linking a folder does not send its contents to the model. Use `@file` to
choose specific text to include in a message.

### Back up and restore a library

1. Finish active work. Choose **Settings → Data & backup → Back up**.
   Save the **unencrypted** `.chipbackup` file outside Chipmunk’s data
   folder. It contains chats, drafts, project assignments, artifacts and
   source copies, Chip and MiniChips histories and drafts, schedules, results
   and captured evidence. Keep it private. Credentials, folder grants and
   active pairings are excluded.
2. Choose **Restore**, select the file and confirm. The app checks the
   format, checksum and size, then stages a new, separate library. The
   current one stays active until you quit and reopen Chipmunk.
3. Reconnect local folders and choose watched files again. Restored
   tasks start paused. Review each task and model before resuming it.
   Shared settings and connections are independent of the backup.
4. Use **Open on launch** in Data & backup to choose the original library
   or another restored copy. Restart to switch. Only one app process
   should use this data folder. A missing selection stops startup so no
   unexpected library can run its scheduled prompts.

Backups have a 256 MiB limit. Export a single chat or artifact as Markdown
when that is all you need. A checksum detects damage. Only restore backups
you trust.

### Advanced recovery for the original library’s sessions only

The commands below cover just the original library’s session files.
Use **Back up** above for projects, versions, jobs and other workspace data.

Quit Chipmunk before copying the session directory so no write is in
flight. `ditto` merges into an existing directory, so the commands below
refuse existing destinations rather than mixing snapshots. Choose a new
timestamped backup path and a fresh move-aside path:

```bash
# Back up (while Chipmunk is closed). Fails if the backup path exists.
set -euo pipefail
SESSIONS="$HOME/Library/Application Support/Chipmunk/sessions"
BACKUP="$HOME/Desktop/Chipmunk-sessions-backup-$(date +%Y%m%d-%H%M%S)"
if [ -e "$BACKUP" ]; then
  echo "Backup destination already exists: $BACKUP" >&2
  exit 1
fi
ditto "$SESSIONS" "$BACKUP"
```

To restore, use the specific backup directory you want; the command
moves any current sessions aside to a new path and fails instead of
overwriting or merging into an existing one:

```bash
# Restore (while Chipmunk is closed). Fails if destinations exist.
set -euo pipefail
SESSIONS="$HOME/Library/Application Support/Chipmunk/sessions"
BACKUP="$HOME/Desktop/Chipmunk-sessions-backup-20261224-120000"
ASIDE="$HOME/Library/Application Support/Chipmunk/sessions.before-restore-$(date +%Y%m%d-%H%M%S)"
if [ ! -d "$BACKUP" ]; then
  echo "Backup directory not found: $BACKUP" >&2
  exit 1
fi
if [ -e "$SESSIONS" ]; then
  if [ -e "$ASIDE" ]; then
    echo "Restore-aside destination already exists: $ASIDE" >&2
    exit 1
  fi
  mv "$SESSIONS" "$ASIDE"
fi
if [ -e "$SESSIONS" ]; then
  echo "Session destination already exists: $SESSIONS" >&2
  exit 1
fi
ditto "$BACKUP" "$SESSIONS"
```

`SessionStore` also provides `backup(to:)` and
`restore(from:to:)` helpers. Backup snapshots every regular session JSON
file byte-for-byte, including hidden, corrupt, identity-mismatched,
invalidly named, and newer-schema files. Restore refuses an existing
destination. Validly named entries are copied byte-for-byte into the
destination, including corrupt, identity-mismatched, and newer-schema
entries, and returned in a `SessionRestoreReport` by category. Invalidly
named JSON files (including hidden files such as `.damaged.json`) are
copied byte-for-byte into a separate sibling
`<destination>.quarantine` directory and listed in
`report.quarantinedFilenames`/`report.quarantineDirectory`, so they remain
available for inspection without entering the active session directory
or blocking healthy sessions. Preserved entries still get rejected by
normal session access when unreadable.

Quarantine publication and destination publication are separate renames,
so the pair is not atomic. If publication stops after the quarantine move
but before the destination move, the complete quarantine is left in
place. Retrying the same restore validates that the existing quarantine
contains exactly the backup's invalidly named files byte-for-byte, leaves
it untouched, and completes the destination publication. An existing
quarantine with different contents is never overwritten or deleted;
restore refuses it and leaves the backup and quarantine intact. An abrupt
stop can also leave an ignored hidden staging directory beside the
destination; a completed destination still causes restore to refuse
rather than overwrite it.

If a write's post-replacement permission check fails, the store rolls
back to the previous contents; if rollback itself fails, it returns
`writeOutcomeUncertain` explaining that the final on-disk state may not
match the error and noting any retained recovery copy. The test suite
exercises these paths with disposable fixture data.

There is no GitHub Actions CI for this repository: verification is done
with the local build, test, and packaging checks above.

### Original Node/web prototype

The original Stage-0 Node/web prototype is archived under
`Legacy/prototype/` (`package.json`, `src/`, `public/`, `tests/`) and is
preserved for reference; it has not been replaced. Its tests run with
`npm test` from `Legacy/prototype/`, or `npm --prefix Legacy/prototype test`
from the repository root. Its runtime session data still uses the repository-root
`data/sessions` store (Git-ignored), so sessions from before the archive
move remain available; a nested `Legacy/prototype/data/` path stays Git-
ignored defensively.

### Storage and guided work

Open **Settings → Storage** to scan the active library’s categorized size
without reading message contents or following symlinks. Preview eligible
completed, read schedule results older than 30, 90 or 180 days and confirm
before removing them. The newest result per task, unread/unfinished/failed
results, chat histories, artifacts and project files are preserved.

Create a scheduled task with the four-step guided setup (goal, sources,
timing, review) or use the advanced editor. In Code, **Edit multiple…**
selects two to five existing files, supports complete proposed replacements
and requires each diff to be reviewed before applying. The transaction checks
each snapshot, then verifies writes and attempts exact rollback if a later
write fails. It cannot claim simultaneous filesystem atomicity or guarantee
rollback after process termination.

[Roadmap delivery audit and competitive benchmark plan](ROADMAP-delivery-audit.md).

To try this without opening a personal repository, press **⌘6**, choose
**Create practice project…** and review one of the two small Python exercises.
The [walkthrough](Coding-real-task-guide.md#practice-from-a-fresh-window)
covers selecting files, testing an unapplied draft on a restricted copy,
comparing project checks, exporting a minimal receipt and reviewing undo.

Use **More → Code → Guided coding task** to complete a real
baseline → selected model proposal → per-diff review → approved verification
workflow. **Revise after failed verification** permits up to three explicitly
reviewed repair rounds while the workflow is open. The edit journal persists
reviewed multi-file edits and supports recovery/undo after a restart; the
entire guided run (its stage, drafts and pending review) does not automatically
resume after quitting. Reopen the project, inspect Recovery and begin a new
reviewed workflow. **Problems** opens recognized compiler/test locations
in indexed files. **Recovery…** handles exact-version review and undo of
saved multi-file batches, never repeated automatically. **New file…** creates
one approved source/text file without overwriting or creating directories.
Named checks in the guided workflow require an explicit supported
test or suite filter. Gradle/Maven require a compatible locally installed
JDK and runner or supported executable project wrapper, with dependencies
available locally. An approved wrapper’s reviewed script text is rechecked
and launched with fixed arguments; the build itself may still access files
and the network with your Mac account’s permissions. The standard Run checks menu also offers unfiltered
presets, including Node. [Real-task coding guide](Coding-real-task-guide.md).

**Code → Subagents** is a bounded independent-review workflow in the
current implementation. Select 2–6 distinct reviewer roles and reviewed
source snapshots (up to six files, 48 KB), then review the plan and approve
the exact number of local model calls. Apple Intelligence runs serially; a compatible local HTTP route can explicitly run two or three independent reviewers per wave. Each role sees only the selected brief and reviewed source snapshots. Optional synthesis receives completed reports and caps excerpts, and requires every required role to succeed. Interrupted waves keep attributed partial evidence, never automatically replay. Stop if needed, inspect saved reports, and save the labeled report in Artifacts. This is advice only: no model action runs tools, edits files, executes checks or writes to external services.


## License

[MIT](../LICENSE)

## Usage and limits

Open **More → Stats**, use **⌥⌘U** or type `/stats`. The active library
records attempts at actual model inference (including separate MiniChips,
coding and scheduled model calls), outcomes, elapsed time and input/output
tokens when reported. Unreported tokens are unknown, not zero or estimated.
The screen shows a rolling day and week by route. Usage metadata is local,
does not contain prompt or response text, and is separate from provider
billing, accounts and usage allowances.

An optional user-controlled rolling 24-hour cap covers all model requests
started in this library. At its limit, the next available slot is calculated
from actual recorded request times. A change requires confirmation. It
does not cancel in-flight requests or alter any provider quota. If usage
storage is damaged, Stats offers a usage-only recovery after confirmation;
it does not erase conversations or change external billing.

On a fresh eligible profile Chipmunk chooses Apple's local model when ready,
without a key, account or paid route. Apple confirms
[no inference charge](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/).
Model-dependent context and system resources still constrain use, and
background/heavy device load can impose rate limits. If unavailable,
choose an already-running local server or configure Apple Intelligence in
System Settings. Chipmunk does not silently enable OS permissions, install
models or fall back to a paid API. Non-model tools remain usable without a
connected model.


### Desktop activity, diagnostics and updates

The menu-bar Activity center shows local outstanding reviews, running or
failed work, even when Desktop Chip is off. Rows display redacted status
rather than prompt, file or account content. Selecting a row opens its
workspace only while that status is current; it does not approve anything.

When troubleshooting Apple Intelligence or a configured local server,
open **Settings → Local models → Diagnostics**. Recheck is explicit and
uses only the configured local model-catalog route. It does not generate a
reply or use a cloud fallback. A copied report omits keys, endpoint addresses,
model names and raw errors. Catalog availability is not a generation test.

From a guided coding task, choose the checkpoint action to review and save
a durable evidence artifact. It records the goal, relative file paths,
reviewed check and observed edit/exit outcomes for each repair round.
Raw output is excluded by default. This is historical evidence, not a
snapshot of your working tree, automatic resume or a reusable approval.

**Settings → Help & shortcuts → Software updates** checks the latest public
stable release from the official GitHub repository on demand, without
GitHub credentials or automatic downloads. It compares version numbers,
not binary trust or compatibility. Review the [Mac release guide](Mac-release.md)
for signing, installation and verification.

### Reviewed context, branching and activity

The regular chat Context control previews the exact prior whole turns you
include in the next local-model reply. It estimates input size without
external tokenizer requests; removing a turn here does not delete history.
Retrying a reviewed local reply requires a new explicit review with the same
selected evidence. Cloud attachments require a separate supported-route
image preview and fresh one-use approval; only a bounded attachment count
remains in the message history. Choose Branch at a saved turn or Edit in new
branch to preserve the original conversation. Use the outline/bookmarks and
the quick switcher (Option-Command-J) to move among existing chats. Reference
windows are read-only saved snapshots and refresh explicitly.

Activity consolidates live review/attention status, due tasks, unread local
results and bounded historical receipts. Opening a row navigates to the
current responsible page or exact available record; it never approves or runs
anything. The menu bar Activity label opens this workspace. Schedule control
can hold automatic runs for a duration or until manually released, without
changing individual pauses, due occurrence ownership, or active work. The
Schedule bell is an optional per-library local preference: explicit macOS
notification authorization, generic message only for new completed/failed
automatic runs, no old/manual replay or history disclosure.

Storage settings preview and confirm removal of older intermediate Artifact
versions of unpinned documents. Current text, source copies, project links,
tags, first and newest five versions, pinned artifacts and unrelated library
files remain. Preview invalidates if the artifact archive changes. No
automatic deletion. Export a private backup before deleting history.

MiniChips independent plans can explicitly choose bounded two- or three-way
local HTTP requests; Apple on-device remains serial. A server can internally
queue requests, and parallel mode is not a speed guarantee. Every in-flight
turn has its own output and usage receipt. Pause after the current batch or
stop all; synthesis waits for all independent successes. Retry preserves the
original route and completed evidence.

Coding named checks preserve the real process exit and record positive,
zero-match, or unconfirmed test-count evidence. A zero exit without evidence
of executed tests is not represented as a verified named test. For .NET,
test and build-only presets are separate; build-only does not run tests.


### Selected local context and activity snapshots

In a regular project chat, use the note icon (Edit project brief) beside saved
prompts. Enter project-specific goals or conventions, then save. The brief
does not change the selected folder, grants, or ordinary sends. Use the
**Review local context** button and separately select **Include project brief
in this local reply** to include exactly the shown revision; edits, project
changes, revoked context or stale review invalidate the prior approval.
A reviewed cloud request has its own unchecked brief control. Linked sends
do not inherit it. The request receipt records that a brief was explicitly
reviewed, not the brief text.

Open **Activity → Review snapshot** to choose the displayed local status,
title and time rows that you want to include. Inspect the exact bounded text,
then copy or save in Artifacts, or prepare a Chip draft. Preparing a draft
appends quoted selected records to the unchanged original Chip conversation,
without sending or approving the actions listed.

In Settings → Appearance, **Import theme…** previews a data-only `.chiptheme`
name and opaque RGB before applying the custom accent. Export preserves
the stored name/color only; the preview shows accessible light/dark variants.
No executable theme code or project/library data is included.

### Code display preferences

Open **Settings → Code** to adjust syntax colors, font size, line-number gutter
and indentation defaults for the native working-copy editor. The source reader
shares display settings; toggling them does not change any source or draft
bytes. The working copy retains native undo and exact diff review before saving.
Storage optimization remains a separate explicit review of eligible historical
results or intermediate artifact revisions; it does not automatically remove
chats, current documents or project files.

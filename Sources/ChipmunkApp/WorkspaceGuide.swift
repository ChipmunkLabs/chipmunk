import SwiftUI

/// The Help window reads no chat content, so it also works before connecting.
struct WorkspaceGuide: View {
    static let windowID = "workspace-help"
    static let destinations: [WorkspaceCommand] = [.chat, .chip, .team, .artifact, .plugins, .code, .review, .schedule, .mac]
    @ObservedObject var model: ChatViewModel
    let commands: WorkspaceCommandCenter
    @Environment(\.openWindow) private var openWindow
    @State private var filter = ""
    @State private var selected: WorkspaceCommand = .chat

    struct Topic: Identifiable {
        let id: WorkspaceCommand
        let title: String
        let steps: [String]
        let note: String
        init(_ id: WorkspaceCommand, _ title: String, _ steps: [String], _ note: String) {
            self.id = id
            self.title = title
            self.steps = steps
            self.note = note
        }
    }

    static let topics = [
        Topic(.chat, "Start a chat", [
            "Choose the on-device model if available. For oMLX, Ollama or LM Studio, start your server and choose Local server. Pick a model under the composer.",
            "Type @ to preview a file or reference. Type / for commands, or press ⌘K to search. Shift-Return adds a line. Return sends.",
            "Press ⌘N for a new chat. Use ⌘F to find in this conversation, ⌘G/⇧⌘G to move between matching messages, or ⌥⌘F to search the workspace.",
            "Open More → Customize sidebar. Check the tools you want visible, then drag or use move up/down to arrange them. The gear opens Settings."
        ], "Save reusable text in Saved prompts (bookmark icon). Cloud requests are separate: check the account, billing route and selected context before sending."),
        Topic(.chip, "Talk to Chip", [
            "Choose Chip’s model and a mode. Try Quiz me for one question at a time.",
            "Use Ask Chip beside a reply or diff to attach an excerpt. Open the same conversation in a floating window with ⌥⌘C.",
            "Enable Desktop Chip in Settings → Menu bar & Chip. Open the menu-bar Activity center to see unresolved work even when the pet is hidden."
        ], "Chip history and drafts are saved on this Mac, separately for each local provider. Use the options menu to start or reopen conversations."),
        Topic(.team, "Work with MiniChips", [
            "Mention @Scout and @Sage in the order you want them to respond. Review the draft before sending.",
            "Pause between replies, retry unfinished work or hand one answer to a teammate.",
            "Use the code button on a reply to stage feedback. Pick a file in Code and review the instructions before requesting an edit."
        ], "Only your mentions assign work. Replies, pasted quotes and search results cannot add teammates automatically."),
        Topic(.artifact, "Write and revise", [
            "Start a document, checklist or code file. Save a version with ⌘S and compare changes in History.",
            "Draft a memo from selected notes and text files. Inspect its source snapshots and check the citations before relying on it.",
            "Export the current text or a saved revision. Review model suggestions before applying them."
        ], "Artifacts live in the library. Exported copies remain on disk after a reset."),
        Topic(.plugins, "Connect a service", [
            "Choose a service and read its setup guide. Connect GitHub through the signed-in CLI or a read-only token.",
            "In a project, review the requested access and destination. Search manually and choose the results to quote.",
            "Use the plugin menu to pause searches, revoke project access or disconnect. View recent actions with the clock button."
        ], "Searches stay read-only. Supported GitHub, Gmail, Slack, Linear and Sentry writes require separate project access and exact one-time approval; no automatic send or retry."),
        Topic(.code, "Work in a local code project", [
            "Open Code with ⌘6. Choose Create practice project and pick a Python challenge. Review the destination and each of the three files. Creating them starts no checks or model requests.",
            "Choose Review guided repair to inspect the sources and the named test. Approve a baseline on a trusted project. Edit locally or review and approve a model suggestion.",
            "Review each exact diff. For a supported two-file Python repair, Test a copy can run one protected unittest in the bundled restricted worker before you write anything.",
            "Only Apply changes your files. Approve a fresh project check to compare the before and after results. Save a checkpoint in Artifacts or inspect recovery to review an undo.",
            "Open a local project folder. Press ⌘P for Quick Open (including file:line), ⇧⌘F to search source or symbols, and ⌘[ or ⌘] to navigate reader history. Use ⌘F/⌘G to find in source and ⌘L to jump to a line.",
            "Press ⌘K, choose Coding, and search for a tool by its name or familiar terms. Add files to your Working set to prefill source candidates for Ask, Plan, Guided, Subagents or multi-file review.",
            "The Working set holds only selected paths and last local byte estimates. Refresh updates metadata without reopening chosen source. Recheck sizes explicitly before adding more files; each source task still reviews fresh eligible bytes.",
            "The native working-copy editor includes line numbers, cursor and byte counts, local undo/redo, indentation, and Find. ⌘S prepares a reviewed diff only; Apply remains a separate approval.",
            "The source reader supports optional local lexical syntax colors for common languages. Toggle the palette icon; your preference persists. Search highlights take priority and exact file bytes remain unchanged.",
            "Open files into bounded local reader tabs. Switch with ⌥⌘[ or ⌥⌘], pin important files, or reopen a recently closed tab. Tabs always read current scoped source; they are not model context.",
            "Use Coding mission to organize a deliberate sequence of reviewed tasks. Mission links open fresh Guided or candidate setup and exact saved records only; each check, model request and edit still needs its own review.",
            "Press ⌥⌘T or use the Task board button to inspect saved Guided checkpoints, Code Subagent reports in the current provider route, and batch recovery records belonging to this project. Opening a record never reruns it.",
            "Pick a text file, then choose Edit. Change the working copy or request a local suggestion.",
            "Read the diff before applying. Use Edit multiple for two to five selected files, review each diff and confirm once. The host checks the original files again.",
            "Use Guided verification-only mode to record named check evidence without requesting or applying edits. Repair mode still requires separate source, model, diff and verification review.",
            "Use Run checks → Local check readiness to inspect installed tool paths and recognized manifests before any execution. A resolvable preset is not proof that dependencies or tests will work.",
            "Use Run checks to inspect a supported command, working directory and limits. Save a reviewed guided-workflow evidence checkpoint in Artifacts."
        ], "Approved checks run project code with your Mac account’s permissions. Only run checks in trusted projects."),
        Topic(.review, "Inspect a change", [
            "Connect GitHub to load a pull request. You can also paste a diff or compare two pieces of text offline.",
            "Use Unified or Split view, press ⌘F to find in the diff, and ⌘G or ⇧⌘G for the next or previous change/match. Add notes and choose a file to limit what the local model reviews.",
            "Enter a focus and choose Review. Verify the feedback against the highlighted lines."
        ], "Review stays local. Chipmunk never posts a review to GitHub."),
        Topic(.schedule, "Schedule a check", [
            "Use the guided setup to choose a goal, sources, cadence and quiet hours. Schedule control can hold automatic runs without changing task-local pause settings.",
            "In Task options, compare an artifact or a single file in a linked local project. The first run saves a baseline. Later checks report changes.",
            "Open Results to inspect evidence, ask the team or save an artifact. Pause future runs from the task menu."
        ], "Chipmunk must be running and the Mac awake. Missed runs catch up once per task. Saved source snapshots are included in backups."),
        Topic(.mac, "Link two Macs", [
            "Host a workspace or share one chat or artifact. Start read-only and compare the verification code and fingerprint before approving.",
            "Use your own SSH tunnel to forward the host’s loopback port. On another Mac or iPhone, connect using your own private connection and the one-time code.",
            "For a writable chat, the host can offer one specific diff from Code to one paired Mac. The recipient can review and answer that request."
        ], "Keep the host awake. Revoke a device or stop sharing to end access. Pair again after the host restarts."),
        Topic(.scratch, "Edit by voice or text", [
            "Open Scratchpad with ⌥⌘V. Paste text and select a passage.",
            "Type a command like “Sort lines” or “Make a checklist”. For speech, enable voice and hold the microphone button to give one command.",
            "Review the transcript and preview. Apply only the intended changes. Press ⌘. to stop."
        ], "Voice requires on-device recognition and macOS permission. Scratchpad edits stay inside Chipmunk."),
        Topic(.activity, "Catch up on local work", [
            "Open More → Activity, use /activity or find Activity in the command palette.",
            "Filter reviews, attention, queued or active work, unread results and history. Select a row to open its saved result or relevant workspace.",
            "Open Schedule control to temporarily pause only automatic runs, or the bell to review optional result notifications."
        ], "Activity never approves a review, dispatches a tool, or starts a model. Code receipts are historical summaries, not verification of the current tree."),
        Topic(.stats, "Understand usage and limits", [
            "Open More → Stats, or type /stats or search for Stats with ⌘K.",
            "Compare recorded requests and provider-reported token amounts. Unknown token counts are never treated as zero.",
            "Set an optional rolling 24-hour request cap to stop new model calls across all inference routes in this library, including multiple calls within one task. Review and confirm before changing the cap."
        ], "Stats covers requests tracked by this library. Apple Intelligence has no per-request charge in Chipmunk, but context and device resources remain finite. External plan quotas and account billing are not inferred."),
        Topic(.settings, "Back up and restore", [
            "Press ⌘, and open Data & backup. Save the unencrypted backup somewhere private.",
            "Restore creates a separate copy. Quit and reopen to switch. Reconnect project folders, choose watched files again and resume tasks as needed.",
            "To return to your previous library, choose it under Open on launch and restart."
        ], "Reset affects the active library and shared settings. Other libraries, exported files and backups stay intact.")
    ]

    static func matches(_ query: String) -> [Topic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return topics.filter { topic in
            term.isEmpty || ([topic.title, topic.id.info.title, topic.note] + topic.steps).contains { $0.localizedStandardContains(term) }
        }
    }

    var body: some View {
        let matches = Self.matches(filter)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack { ChipmunkMark(size: 28); Text("Chipmunk Help").font(.headline) }
                TextField("Find a topic", text: $filter).workspaceField()
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(matches) { topic in
                            Button { selected = topic.id } label: {
                                Label(topic.id.info.title, systemImage: topic.id.info.icon)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).frame(height: 31)
                                    .contentShape(Rectangle())
                            }.buttonStyle(WorkspaceButtonStyle(radius: 9))
                                .background(selected == topic.id ? Color.primary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 9))
                        }
                    }
                }
            }.padding(16).frame(width: 209).background(Color.primary.opacity(0.03))
            Divider()
            if let topic = matches.first(where: { $0.id == selected }) ?? matches.first {
                ScrollView {
                    VStack(alignment: .leading, spacing: 19) {
                        Text(topic.title).font(.system(size: 26, weight: .semibold, design: .rounded)).accessibilityAddTraits(.isHeader)
                        ForEach(Array(topic.steps.enumerated()), id: \.offset) { n, line in
                            HStack(alignment: .firstTextBaseline, spacing: 11) {
                                Text("\(n + 1)").font(.callout.bold()).foregroundStyle(Color.warmAccent)
                                Text(line).lineSpacing(3).textSelection(.enabled)
                            }
                        }
                        Divider()
                        Text(topic.note).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Open \(topic.id.info.title)") {
                                commands.showWorkspace(topic.id, model: model, openWindow: openWindow)
                            }.buttonStyle(ActionStyle(.primary)).disabled(model.resetting || model.changingProvider)
                            if let index = Self.destinations.firstIndex(of: topic.id) {
                                Text("⌘\(index + 1)").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(26)
                }.id(topic.id)
            } else {
                VStack {
                    Text("No matching topics").font(.headline)
                    Button("Clear search") { filter = "" }.buttonStyle(ActionStyle(.secondary, compact: true))
                }.frame(maxWidth: .infinity)
            }
        }.frame(minWidth: 625, minHeight: 408)
            .onChange(of: filter) { _ in
                if !matches.contains(where: { $0.id == selected }), let first = matches.first { selected = first.id }
            }
    }
}

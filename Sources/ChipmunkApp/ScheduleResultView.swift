import SwiftUI

struct ScheduleTaskRow: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var book: ScheduleBook
    let task: ScheduledPrompt
    let queue: [UUID]
    let edit: () -> Void
    let duplicate: () -> Void
    let remove: () -> Void
    let show: (UUID) -> Void
    @State private var stopping = false
    private var running: Bool { book.active?.taskID == task.id }
    private var latest: ScheduleRun? { book.runs.first { $0.taskID == task.id } }
    private var waiting: String? { book.unavailable(task, model: model) }
    private var disabled: Bool { book.needsFlush || book.loadFailed }

    private var timing: String {
        guard let next = task.nextFire else { return "No future runs" }
        if task.paused { return "Paused" }
        if book.archive.hold != nil { return "Automatic runs on hold" }
        if book.needsFlush { return "Waiting for Schedule to save" }
        if let waiting { return waiting }
        if task.isDue(at: book.now) && task.isQuiet(at: book.now) { return "Queued until quiet hours end" }
        if queue.count > 1, let position = queue.firstIndex(of: task.id) {
            return "Queued · \(position + 1) of \(queue.count)"
        }
        if task.isDue(at: book.now) { return model.isGenerating ? "Queued · Waiting for the model" : "Due now" }
        return "Next · \(task.formatted(next))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 11) {
                Image(systemName: task.paused ? "pause" : task.cadence.icon)
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(Color.warmAccent)
                    .frame(width: 36, height: 36).background(Color.warmAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: task.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(verbatim: task.summary + "  ·  " + task.modelID).lineLimit(1).font(.callout)
                        .foregroundStyle(Color.readableSecondary).help(task.endpoint)
                }
                Spacer(minLength: 4)
                if running {
                    Button(stopping ? "Stopping…" : "Stop") {
                        stopping = true
                        model.stopWorkspaceTask(for: .schedule)
                    }.buttonStyle(ActionStyle(compact: true)).disabled(stopping)
                } else {
                    Button { if book.run(task.id, using: model), let run = book.runs.first { show(run.id) } } label: {
                        Label("Run now", systemImage: "play.fill")
                    }
                    .buttonStyle(ActionStyle(compact: true))
                    .disabled(disabled || waiting != nil || !model.canPickModel)
                    .help("Run now. Future occurrences stay scheduled.")
                }
                Menu {
                    Button("Edit…", action: edit).disabled(running)
                    Button("Duplicate…", action: duplicate)
                    if task.nextFire != nil {
                        Button(task.paused ? "Resume task" : "Pause future runs") { book.togglePause(task.id) }
                    }
                    Divider()
                    Button("Delete task…", role: .destructive, action: remove).disabled(running)
                } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
                .menuStyle(.button).buttonStyle(WorkspaceButtonStyle()).menuIndicator(.hidden).fixedSize()
                .disabled(disabled).accessibilityLabel("Options for \(task.title)")
            }
            Text(verbatim: task.prompt).font(.callout).foregroundStyle(Color.readableSecondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if let file = task.scope?.file {
                Label(file.relative, systemImage: "doc.text.magnifyingglass").font(.callout).lineLimit(1).truncationMode(.middle)
            } else if let id = task.scope?.artifactID {
                Label(model.artifacts.items.first { $0.id == id }?.displayTitle ?? "Missing artifact", systemImage: "doc.text")
                    .font(.callout).lineLimit(1)
            }
            if task.scope?.sourceID != nil {
                if let detail = task.lastSummary, let check = task.lastCheck {
                    Text("\(detail) · \(check.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: task.paused ? "pause.circle" : "clock")
                Text(timing).lineLimit(2).help(timing)
                Spacer(minLength: 2)
                if let latest {
                    Button { show(latest.id) } label: {
                        HStack(spacing: 5) {
                            if latest.unread { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
                            Text(latest.state == .complete ? "View result" : latest.state.rawValue)
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                    }.buttonStyle(ActionStyle(.quiet, compact: true))
                }
            }.font(.callout).foregroundStyle(Color.readableSecondary).frame(minHeight: 26)
        }
        .padding(.horizontal, 15).padding(.top, 14).padding(.bottom, 8)
        .background(Color.primary.opacity(0.026), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.085)))
        .onChange(of: running) { _ in stopping = false }
    }
}

struct ScheduleResultView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var book: ScheduleBook
    let run: ScheduleRun
    let back: () -> Void
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var deleting = false
    @State private var copied = false
    @State private var stopping = false
    @State private var sourceIssue: String?
    private var running: Bool { run.state == .running }
    private var task: ScheduledPrompt? { book.tasks.first { $0.id == run.taskID } }

    @ViewBuilder private var shareActions: some View {
        Button { copied = MessageClipboard.copy(run.output) } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
        }.buttonStyle(ActionStyle(.quiet, compact: true))
        AskChipButton(chip: model.chip, title: run.title, text: run.output, labeled: true)
        Button("Ask team") {
            model.stageTeamReview(run)
            navigate(.team)
        }.buttonStyle(ActionStyle(compact: true)).disabled(model.miniChips.loadFailed)
    }

    @ViewBuilder private var saveActions: some View {
        Button("Save to Artifacts") {
            model.artifacts.create(title: run.title, body: run.output, label: "Saved from Schedule")
            navigate(.artifact)
        }.buttonStyle(ActionStyle(compact: true))
        Button("Continue in chat") {
            model.appendToChat(ComposerReference.quoted(name: run.title, content: run.output) + "\n\n")
            navigate(.chat)
        }.buttonStyle(ActionStyle(.primary, compact: true)).disabled(model.isStreaming)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BackToChat(action: back, title: "Schedule").foregroundStyle(Color.readableSecondary)
                Spacer()
                if running {
                    ProgressView().controlSize(.small)
                    Button(stopping ? "Stopping…" : "Stop") {
                        stopping = true
                        model.stopWorkspaceTask(for: .schedule)
                    }.buttonStyle(ActionStyle(compact: true)).disabled(stopping)
                } else {
                    if let task {
                        Button(task.prompt == run.prompt && task.modelID == run.modelID ? "Run again" : "Run updated task") {
                            if book.run(run.taskID, using: model) { back() }
                        }
                        .buttonStyle(ActionStyle(compact: true))
                        .disabled(book.unavailable(task, model: model) != nil || !model.canPickModel || book.needsFlush)
                    }
                    Button { deleting = true } label: { Image(systemName: "trash").frame(width: 28, height: 28) }
                        .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Delete result")
                        .disabled(book.needsFlush)
                }
            }.frame(height: 52).padding(.horizontal, 16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    Text(verbatim: run.title).font(.system(size: 25, weight: .semibold, design: .rounded))
                    HStack(spacing: 8) {
                        Label(run.state.rawValue, systemImage: run.state.icon)
                        Text("·")
                        Text(run.started.formatted(date: .abbreviated, time: .shortened))
                        Text("·")
                        Text(verbatim: run.modelID).lineLimit(1)
                    }.font(.callout).foregroundStyle(Color.readableSecondary)
                    DisclosureGroup(run.scheduledFor.map { "Scheduled for " + $0.formatted(date: .abbreviated, time: .shortened) }
                                    ?? "Manual run · View prompt") {
                        Text(verbatim: run.prompt).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                    }
                    .padding(13).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                    if let preference = run.preference {
                        DisclosureGroup("Preference used for this task") {
                            Text(verbatim: preference).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if let evidence = run.change {
                        ScheduleEvidenceView(change: evidence, library: model.artifacts)
                        if let file = task?.scope?.file, evidence.new.id == file.id {
                            Button {
                                do {
                                    try model.coding.open(file, projects: model.projects)
                                    sourceIssue = nil
                                    navigate(.code)
                                } catch { sourceIssue = error.localizedDescription }
                            } label: {
                                Label("Open current file in Code", systemImage: "chevron.left.forwardslash.chevron.right")
                            }.buttonStyle(ActionStyle(.secondary, compact: true))
                                .disabled(model.projectActions.busy || model.projectActions.waiting || file.projectPath(in: model.projects) == nil)
                            if let sourceIssue { Text(sourceIssue).font(.callout).foregroundStyle(.orange) }
                        }
                    }
                    if let issue = book.issue { Text(issue).font(.callout).foregroundStyle(Color.orange) }
                    if let problem = run.problem {
                        Label(problem, systemImage: run.state.icon).foregroundStyle(Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if running {
                        Text(verbatim: book.liveText.isEmpty ? "Waiting for the first words…" : book.liveText)
                            .textSelection(.enabled).font(.system(size: 15))
                    } else if !run.output.isEmpty {
                        MarkdownView(content: run.output).equatable().textSelection(.enabled)
                    }
                }.frame(maxWidth: 720, alignment: .leading).padding(24).frame(maxWidth: .infinity)
            }
            if !running && !run.output.isEmpty {
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) {
                        shareActions
                        Spacer(minLength: 0)
                        saveActions
                    }
                    VStack(spacing: 10) {
                        HStack(spacing: 12) { shareActions }
                        HStack(spacing: 9) { saveActions }
                    }.frame(maxWidth: .infinity)
                }.padding(16)
            }
        }
        .onChange(of: run.state) { state in if state != .running { book.markRead(run.id) } }
        .confirmationDialog("Delete this result?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete result", role: .destructive) { book.removeRun(run.id); back() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The task and all other results will stay on this Mac.") }
    }
}

private struct ScheduleEvidenceView: View {
    let change: ScheduleChange
    @ObservedObject var library: ArtifactLibrary
    @Environment(\.runWorkspaceCommand) var navigate
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(change.new.name, systemImage: "doc.text").font(.headline).lineLimit(1)
                Spacer()
                if library.items.contains(where: { $0.id == change.new.id }) {
                    Button("Open current") {
                        library.select(change.new.id)
                        navigate(.artifact)
                    }.buttonStyle(ActionStyle(.secondary, compact: true))
                }
            }
            DisclosureGroup(change.old == nil ? "View baseline" : "Compare saved snapshots", isExpanded: $expanded) {
                if expanded {
                    if let old = change.old, old.text != change.new.text,
                       let patch = try? ReviewPatch.compare(old.text, change.new.text, name: "Source") {
                        DiffViewer(files: patch.files).frame(height: 255)
                    } else {
                        Text(verbatim: change.new.text).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }.padding(13).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }
}

extension ChatViewModel {
    func stageTeamReview(_ run: ScheduleRun) {
        guard !resetting, !miniChips.loadFailed else { return }
        miniChips.select(MiniChipArchive.teamID)
        let names = miniChips.members.filter(\.active).prefix(2).map { "@" + $0.name }.joined(separator: " ")
        let prompt = names + " Review the findings and check the evidence. Suggest one next step."
        let excerpt = ComposerReference.quoted(name: run.title, content: String(run.output.prefix(6_000)))
        var briefing = [prompt, excerpt]
        if let evidence = run.change { briefing.append(String(evidence.prompt.prefix(8_000))) }
        miniChips.draft += (miniChips.draft.isEmpty ? "" : "\n\n") + briefing.joined(separator: "\n\n")
    }
}

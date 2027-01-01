import SwiftUI
import ChipmunkCore

enum QuickChatScope: String, CaseIterable, Identifiable, Sendable {
    case active = "Active", pinned = "Pinned", projects = "Projects", archived = "Archived"
    var id: Self { self }
}

/// Exact project/location identity retained only in the ephemeral picker.
struct QuickChatLocationStamp: Hashable, Sendable {
    enum Folder: Hashable, Sendable {
        case local(String)
        case remote(String, String)

        init(_ value: ProjectFolder) {
            switch value {
            case .local(let path): self = .local(path)
            case .remote(let host, let path): self = .remote(host, path)
            }
        }
    }

    let projectID: UUID?
    let projectName: String?
    let localOnly: Bool?
    let projectTint: String?
    let folder: Folder?
    let sectionID: UUID?
    let sectionName: String?

    init(chatID: String, projects: ChatProjects, index: ChatIndex) {
        let project = projects.project(for: chatID)
        let section = index.effectiveSection(for: chatID, project: project?.id)
        projectID = project?.id
        projectName = project?.name
        localOnly = project?.localOnly
        projectTint = project?.tint?.rawValue
        folder = projects.folder(for: chatID).map(Folder.init)
        sectionID = section?.id
        sectionName = section?.name
    }

    var display: String {
        let labels = [sectionName, projectName, projectID == nil && folder != nil ? "Linked folder chat" : nil]
            .compactMap { $0 }
        return (labels.isEmpty ? "Standalone chat" : labels.joined(separator: " / ")) + (localOnly == true ? " · Local only" : "")
    }
}

/// The switcher works from existing sidebar summaries, never scanning full
/// conversation files while a query is typed.
struct QuickChatEntry: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let preview: String
    let updatedAt: Date
    let messageCount: Int
    let locationStamp: QuickChatLocationStamp
    var projectID: UUID? { locationStamp.projectID }
    var sectionID: UUID? { locationStamp.sectionID }
    var location: String { locationStamp.display }
    let pinned: Bool
    let archived: Bool
    let hasDraft: Bool
    let current: Bool

    static func make(sessions: [SessionSummary], projects: ChatProjects, index: ChatIndex,
                     currentID: String?) -> [Self] {
        guard projects.valid else { return [] }
        return sessions.map { chat in
            Self(id: chat.id, title: chat.displayTitle, preview: chat.firstPromptPreview ?? "",
                 updatedAt: chat.updatedAt, messageCount: chat.messageCount,
                 locationStamp: QuickChatLocationStamp(chatID: chat.id, projects: projects, index: index),
                 pinned: index.pins.contains(chat.id), archived: index.archived.contains(chat.id),
                        hasDraft: !(index.drafts[chat.id]?.isEmpty ?? true), current: chat.id == currentID)
        }
    }

    static func filtered(_ entries: [Self], scope: QuickChatScope, query: String) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = term.split(whereSeparator: \.isWhitespace).map(String.init)
        return entries.filter { entry in
            guard !Task.isCancelled else { return false }
            switch scope {
            case .active: guard !entry.archived else { return false }
            case .pinned: guard entry.pinned && !entry.archived else { return false }
            case .projects: guard entry.projectID != nil && !entry.archived else { return false }
            case .archived: guard entry.archived else { return false }
            }
            return words.allSatisfy { word in
                entry.title.localizedStandardContains(word) || entry.location.localizedStandardContains(word)
                    || entry.preview.localizedStandardContains(word)
            }
        }.sorted { first, second in
            if !term.isEmpty {
                let a = first.title.localizedCaseInsensitiveCompare(term) == .orderedSame
                let b = second.title.localizedCaseInsensitiveCompare(term) == .orderedSame
                if a != b { return a }
            }
            if first.pinned != second.pinned { return first.pinned }
            if first.updatedAt != second.updatedAt { return first.updatedAt > second.updatedAt }
            return first.id < second.id
        }
    }
}

private struct QuickChatRequest: Hashable, Sendable {
    let entries: [QuickChatEntry]
    let scope: QuickChatScope
    let query: String
}

enum QuickChatIssue: String, LocalizedError {
    case unavailable = "This chat is no longer available. Choose another conversation."
    case changed = "The chat or its project location changed. Review the choices and select it again."
    case draft = "Your current draft could not be saved. Keep this window open and fix conversation storage before switching."
    case busy = "Wait for current work to finish before switching chats."
    var errorDescription: String? { rawValue }
}

/// Revalidate the exact selected chat before touching navigation. A failed
/// original-draft save is not permission to move away from that draft.
@MainActor enum QuickChatNavigation {
    private static func ready(_ model: ChatViewModel) -> Bool {
        !model.resetting && !model.changingProvider && !model.branchingChat && !model.isGenerating
            && !model.projectActions.busy && !model.projectActions.waiting && !model.history.loadFailed
            && model.projects.valid
    }

    private static func matches(_ choice: QuickChatEntry, model: ChatViewModel) -> Bool {
        let index = model.history.index
        return model.sessions.contains(where: { $0.id == choice.id })
            && QuickChatLocationStamp(chatID: choice.id, projects: model.projects, index: index) == choice.locationStamp
            && index.pins.contains(choice.id) == choice.pinned
            && index.archived.contains(choice.id) == choice.archived
            && (!(index.drafts[choice.id]?.isEmpty ?? true)) == choice.hasDraft
    }

    static func open(_ choice: QuickChatEntry, model: ChatViewModel) async throws {
        guard ready(model) else { throw QuickChatIssue.busy }
        guard model.sessions.contains(where: { $0.id == choice.id }) else { throw QuickChatIssue.unavailable }
        guard matches(choice, model: model) else { throw QuickChatIssue.changed }
        model.history.flush()
        guard model.history.issue == nil else { throw QuickChatIssue.draft }
        let epoch = model.resetEpoch
        // The authorizer runs again inside openSession after the storage actor
        // returns, before committing a new current chat or selecting its draft.
        let authorized: @MainActor () -> Bool = {
            model.resetEpoch == epoch && ready(model) && matches(choice, model: model)
        }
        if model.current?.id != choice.id { await model.openSession(id: choice.id, authorized: authorized) }
        guard authorized() else { throw QuickChatIssue.changed }
        guard model.current?.id == choice.id else { throw QuickChatIssue.unavailable }
    }
}

struct QuickChatSwitchCommands {
    let show: () -> Void
    let available: Bool
}

private struct QuickChatSwitchKey: FocusedValueKey { typealias Value = QuickChatSwitchCommands }
extension FocusedValues {
    var quickChatSwitch: QuickChatSwitchCommands? {
        get { self[QuickChatSwitchKey.self] }
        set { self[QuickChatSwitchKey.self] = newValue }
    }
}

struct QuickChatSwitcher: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var history: ChatHistory
    let choose: (QuickChatEntry) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scope: QuickChatScope = .active
    @State private var query = ""
    @State private var range: NSRange?
    @State private var focused = true
    @State private var selectedID: String?
    @State private var results: [QuickChatEntry] = []
    @State private var applied: QuickChatRequest?
    @State private var switching = false
    @State private var issue: String?

    private var request: QuickChatRequest {
        QuickChatRequest(entries: QuickChatEntry.make(sessions: model.sessions, projects: model.projects,
                                                      index: history.index, currentID: model.current?.id),
                         scope: scope, query: query)
    }
    private var rows: [QuickChatEntry] { applied == request ? results : [] }
    private var selected: QuickChatEntry? { rows.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.readableSecondary)
                ComposerField(text: $query, selection: $range, focused: $focused, fontSize: 17, lines: 1...1,
                              label: "Filter saved chats", enabled: !switching, onKey: handle)
                    .overlay(alignment: .leading) {
                        if query.isEmpty {
                            Text("Switch to a saved chat…").font(.system(size: 17))
                                .foregroundStyle(Color.readablePlaceholder).allowsHitTesting(false)
                        }
                    }
                Button("Esc") { dismiss() }.buttonStyle(ActionStyle(.quiet, compact: true))
                    .keyboardShortcut(.cancelAction).disabled(switching)
            }.padding(.horizontal, 7).padding(.top, 4)
            Picker("Chat scope", selection: $scope) {
                ForEach(QuickChatScope.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().disabled(switching)
            Divider()
            HStack(alignment: .top, spacing: 10) {
                resultList
                Divider()
                preview
            }.frame(height: 340)
            Divider()
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Text("↑ ↓ Navigate   ↩ Open   Esc Close").font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                Button(switching ? "Opening…" : "Open chat") {
                    if let selected { pick(selected) }
                }.buttonStyle(ActionStyle(.primary, compact: true)).disabled(switching || selected == nil)
            }.padding(.horizontal, 4)
        }.padding(14).frame(width: 660)
            .background(WorkspaceBackground())
            .interactiveDismissDisabled(switching)
            .task(id: request) { await update(request) }
    }

    private var resultList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if applied != request { ProgressView().controlSize(.small); Text("Filtering…") }
                else { Text("\(rows.count) chats") }
                Spacer()
                if rows.count > 250 { Text("First 250 shown · type to narrow").lineLimit(1) }
            }.font(.caption).foregroundStyle(Color.readableSecondary).padding(.horizontal, 6)
            if applied == request && rows.isEmpty {
                VStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(Color.readableSecondary)
                    Text("No matching chats").font(.callout.weight(.medium))
                    Text("Try a different title, project or scope.").font(.caption).foregroundStyle(Color.readableSecondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(rows.prefix(250)) { entry in
                                Button { selectedID = entry.id; pick(entry) } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: entry.pinned ? "pin.fill" : entry.projectID == nil ? "bubble.left" : "folder")
                                            .foregroundStyle(Color.readableSecondary).frame(width: 20)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(verbatim: entry.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                                            Text(verbatim: entry.location).font(.caption2).foregroundStyle(Color.readableSecondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                        if entry.hasDraft { Image(systemName: "pencil.line").font(.caption).foregroundStyle(Color.readableSecondary).help("Has unsent draft") }
                                        if entry.current { Text("Current").font(.caption2).foregroundStyle(Color.readableSecondary) }
                                    }.padding(8).contentShape(Rectangle())
                                        .background(Color.primary.opacity(entry.id == selectedID ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
                                }.buttonStyle(.plain).disabled(switching).id(entry.id)
                                    .accessibilityLabel(entry.title + ", " + entry.location + (entry.current ? ", current chat" : "") + (entry.hasDraft ? ", has draft" : ""))
                                    .accessibilityAddTraits(entry.id == selectedID ? .isSelected : [])
                                    .onHover { if $0 && !switching { selectedID = entry.id } }
                            }
                        }
                    }.onChange(of: selectedID) { id in if let id { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }.frame(width: 340)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let selected {
                Text("Saved chat").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                Text(verbatim: selected.title).font(.headline).lineLimit(3)
                Text(verbatim: selected.location).font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(2)
                Label("\(selected.messageCount) \(selected.messageCount == 1 ? "message" : "messages")", systemImage: "bubble.left.and.bubble.right")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                Text("Updated \(selected.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).foregroundStyle(Color.readableSecondary)
                if selected.hasDraft {
                    Label("Unsent draft preserved", systemImage: "pencil.line").font(.caption)
                        .foregroundStyle(Color.readableSecondary)
                }
                Divider()
                Text("First prompt preview").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                Text(verbatim: selected.preview.isEmpty ? (selected.messageCount == 0 ? "No sent messages yet." : "No preview available.") : selected.preview)
                    .font(.callout).lineLimit(5).textSelection(.enabled)
                if selected.archived { Text("Archived · opening does not unarchive it").font(.caption2).foregroundStyle(Color.readableSecondary) }
            } else {
                Text("Select a conversation").font(.headline)
                Text("Preview a saved chat without opening it.").font(.caption).foregroundStyle(Color.readableSecondary)
            }
            Spacer(minLength: 0)
            Text("Local selection only. No model calls.").font(.caption2).foregroundStyle(Color.readableSecondary)
        }.frame(maxWidth: .infinity, alignment: .topLeading).padding(8)
    }

    private func update(_ next: QuickChatRequest) async {
        if !next.query.isEmpty { try? await Task.sleep(nanoseconds: 90_000_000) }
        guard !Task.isCancelled else { return }
        let worker = Task.detached(priority: .userInitiated) { QuickChatEntry.filtered(next.entries, scope: next.scope, query: next.query) }
        let found = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        guard !Task.isCancelled, next == request else { return }
        let sameQuery = applied?.query == next.query && applied?.scope == next.scope
        results = found
        applied = next
        let visible = found.prefix(250)
        if !sameQuery || !visible.contains(where: { $0.id == selectedID }) {
            selectedID = next.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (visible.first(where: { !$0.current }) ?? visible.first)?.id : visible.first?.id
        }
    }

    private func handle(_ key: ComposerField.Key) -> Bool {
        guard !switching else { return true }
        switch key {
        case .previous, .next:
            let visible = Array(rows.prefix(250))
            guard !visible.isEmpty else { return true }
            let index = visible.firstIndex { $0.id == selectedID } ?? 0
            selectedID = visible[ShortcutList.move(index, count: visible.count, forward: key == .next)].id
        case .accept: if let selected { pick(selected) }
        case .dismiss: dismiss()
        case .tab: return false
        }
        return true
    }

    private func pick(_ entry: QuickChatEntry) {
        guard !switching, rows.contains(where: { $0.id == entry.id }) else { return }
        switching = true
        issue = nil
        Task {
            do { try await choose(entry); dismiss() }
            catch { issue = error.localizedDescription; switching = false; focused = true }
        }
    }
}
